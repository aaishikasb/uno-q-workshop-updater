#!/usr/bin/env python3
"""Verify and seed optional local caches before the official board updater."""
import hashlib
import json
import pathlib
import re
import shutil
import tarfile
import shlex
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent
LOCK = '/tmp/unoq-workshop-setup.lock'


def checked_file(directory, name, digest):
    if not re.fullmatch(r'[A-Za-z0-9_.%+~:-]+', name) or name in ('.', '..'):
        raise ValueError(f'Unsafe cache filename: {name!r}')
    if not re.fullmatch(r'[0-9a-f]{64}', digest):
        raise ValueError(f'Invalid checksum for {name}')
    path = directory / name
    with path.open('rb') as stream:
        h = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            h.update(block)
    if h.hexdigest() != digest:
        raise ValueError(f'Cache checksum mismatch: {path}')
    return path


def caches(root):
    images, packages = [], []
    directory = root / 'image-cache'
    if directory.exists():
        manifest = json.loads((directory / 'manifest.json').read_text())
        if manifest['architecture'] != 'linux/arm64':
            raise ValueError('Image cache must be linux/arm64')
        for item in manifest['images']:
            if not re.fullmatch(r'[A-Za-z0-9_./:-]+', item['image']):
                raise ValueError('Invalid image reference')
            if not re.fullmatch(r'sha256:[0-9a-f]{64}', item['image_id']):
                raise ValueError('Invalid image ID')
            path = checked_file(directory, item['file'], item['sha256'])
            if path.stat().st_size != item['bytes']:
                raise ValueError(f'Wrong archive size: {path}')
            images.append((path, item['image'], item['image_id']))
    directory = root / 'package-cache'
    if directory.exists():
        for line in (directory / 'SHA256SUMS').read_text().splitlines():
            digest, name = line.split('  ', 1)
            if not name.endswith('.deb'):
                raise ValueError('Package cache may only contain .deb files')
            packages.append(checked_file(directory, name, digest))
    updates = root / 'arduino-cache'
    if updates.exists():
        for line in (root / 'cache-spec/arduino-packages').read_text().splitlines():
            digest, name = line.split('  ', 1)
            packages.append(checked_file(updates, name, digest))
    return images, packages


def release_base(root):
    origin = subprocess.check_output(['git', 'remote', 'get-url', 'origin'],
                                     cwd=root, text=True).strip()
    match = re.fullmatch(r'(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([\w.-]+/[\w.-]+?)(?:\.git)?/?', origin)
    if not match:
        raise ValueError('Use a GitHub origin containing the unoq-cache-v1 release.')
    return f'https://github.com/{match[1]}/releases/download/unoq-cache-v1'


def prepare(root):
    spec = root / 'cache-spec'
    manifest = json.loads((spec / 'manifest.json').read_text())
    for folder, metadata in [('image-cache', 'manifest.json'), ('package-cache', 'SHA256SUMS')]:
        dest = root / folder
        if dest.exists():
            # Preserve existing caches, including locally verified newer snapshots.
            continue
        base = release_base(root)
        print(f'Downloading {folder} from {base}...', flush=True)
        with tempfile.TemporaryDirectory(dir=root, prefix='.unoq-download-') as tmp:
            stage = pathlib.Path(tmp) / folder
            stage.mkdir()
            def fetch(name, target):
                subprocess.run(['curl', '--fail', '--location', '--retry', '3',
                                '--output', str(target), f'{base}/{name}'], check=True)
            if folder == 'image-cache':
                for item in manifest['images']:
                    fetch(item['file'], stage / item['file'])
            else:
                archive = pathlib.Path(tmp) / 'packages.tar'
                fetch('packages.tar', archive)
                with tarfile.open(archive, 'r:') as bundle:
                    for line in (spec / metadata).read_text().splitlines():
                        _, name = line.split('  ', 1)
                        member = bundle.getmember(name)
                        if not member.isfile():
                            raise ValueError(f'Expected a regular package file: {name}')
                        with bundle.extractfile(member) as src, (stage / name).open('wb') as out:
                            shutil.copyfileobj(src, out)
            shutil.copyfile(spec / metadata, stage / metadata)
            caches(pathlib.Path(tmp))
            stage.rename(dest)
    updates = root / 'arduino-cache'
    updates.mkdir(exist_ok=True)
    for line in (spec / 'arduino-packages').read_text().splitlines():
        digest, name = line.split('  ', 1)
        if (updates / name).exists():
            continue
        package, version, arch = name.split('_')
        url = f'https://apt-repo.arduino.cc/pool/main/a/{package}/{package}_{version}-1_{arch}'
        with tempfile.TemporaryDirectory(dir=updates) as tmp:
            target = pathlib.Path(tmp) / name
            subprocess.run(['curl', '--fail', '--location', '--retry', '3', '--output',
                            str(target), url], check=True)
            checked_file(target.parent, name, digest).rename(updates / name)
    images, packages = caches(root)
    if not images or not packages:
        raise ValueError('Both image and package caches must contain entries.')
    print(f'Cache ready: {len(images)} images and {len(packages)} packages.')


def remote(serial, command, *, locked=False, capture=True, stdin=None, timeout=120):
    if locked:
        command = f'flock -n {LOCK} bash -c {shlex.quote(command)}'
    result = subprocess.run(['adb', '-s', serial, 'shell', '-T', command],
                            stdin=stdin, stdout=subprocess.PIPE if capture else None,
                            text=capture, check=True, timeout=timeout)
    return result.stdout.strip() if capture else ''


def seed(serial, root=ROOT):
    images, packages = caches(root)
    if not images and not packages:
        print('No local caches; using normal online updates.', flush=True)
        return
    remote(serial, 'true', locked=True)
    package_hashes = {}
    if packages:
        for line in (root / 'package-cache/SHA256SUMS').read_text().splitlines():
            digest, name = line.split('  ', 1)
            package_hashes[name] = digest
        if (root / 'arduino-cache').exists():
            for line in (root / 'cache-spec/arduino-packages').read_text().splitlines():
                digest, name = line.split('  ', 1)
                package_hashes[name] = digest
        output = remote(serial, 'cd /var/cache/apt/archives && sha256sum -- *.deb 2>/dev/null || true')
        existing = {}
        for line in output.splitlines():
            if '  ' in line:
                digest, name = line.split('  ', 1)
                existing[name] = digest
        pending = [p for p in packages if existing.get(p.name) != package_hashes[p.name]]
        print(f'Package cache: {len(packages) - len(pending)} already verified; '
              f'{len(pending)} to transfer.', flush=True)
        packages = pending
    missing = []
    for path, tag, image_id in images:
        current = remote(serial, "docker image inspect --format '{{.Id}}' " +
                         shlex.quote(tag) + ' 2>/dev/null || true')
        if current == image_id:
            print(f'Cache image already present: {tag}', flush=True)
        else:
            missing.append((path, tag, image_id))
    # Leave room for APT unpacking; never prune existing applications automatically.
    required = sum(p.stat().st_size for p, _, _ in missing)
    required += 2 * sum(p.stat().st_size for p in packages) + 1024**3
    free = int(remote(serial, "df -Pk /var/lib/docker | awk 'NR==2 {print $4}'")) * 1024
    if free < required:
        raise RuntimeError(f'Cache needs {required / 1024**3:.1f} GiB free including update headroom; '
                           f'board has {free / 1024**3:.1f} GiB. Review unused images before retrying.')
    if packages:
        staging = remote(serial, 'mktemp -d /home/arduino/.unoq-cache.XXXXXX')
        if not re.fullmatch(r'/home/arduino/\.unoq-cache\.[A-Za-z0-9]+', staging):
            raise RuntimeError('Unexpected remote staging directory')
        print(f'Loading {len(packages)} cached Debian packages over USB...', flush=True)
        # Only transfer missing packages; an interrupted copy can safely overwrite
        # this private staging directory, never APT's live archive files.
        with tempfile.TemporaryDirectory(prefix='unoq-cache-') as directory:
            checksums = pathlib.Path(directory) / 'SHA256SUMS'
            checksums.write_text(''.join(f'{package_hashes[p.name]}  {p.name}\n' for p in packages))
            for attempt in range(3):
                try:
                    subprocess.run(['adb', '-s', serial, 'push', *map(str, packages),
                                    str(checksums), staging + '/'],
                                   check=True, stdout=subprocess.DEVNULL, timeout=600)
                    break
                except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
                    if attempt == 2:
                        raise
                    print('Package USB transfer interrupted; retrying in 3 seconds...', flush=True)
                    time.sleep(3)
        install = (f'cd {shlex.quote(staging)} && sha256sum -c SHA256SUMS >/dev/null && '
                   'install -m 0644 -- *.deb /var/cache/apt/archives/ && '
                   'cd /var/cache/apt/archives && sha256sum -c ' +
                   shlex.quote(staging + '/SHA256SUMS') + ' >/dev/null')
        command = ('source /home/arduino/.env; '
                   'printf "%s\\n" "$UNOQ_DEFAULT_PASSWORD" | sudo -S -k -p "" sh -c ' +
                   shlex.quote(install))
        remote(serial, command, locked=True, capture=False)
        remote(serial, 'rm -rf -- ' + shlex.quote(staging))
        print('Cached Debian packages installed and verified; APT will choose versions.', flush=True)
    for path, tag, image_id in missing:
        print(f'Loading cached image over USB: {tag}', flush=True)
        with path.open('rb') as stream:
            remote(serial, 'docker image load', locked=True, capture=False,
                   stdin=stream, timeout=1800)
        actual = remote(serial, "docker image inspect --format '{{.Id}}' " + shlex.quote(tag))
        if actual != image_id:
            raise RuntimeError(f'Loaded image ID mismatch: {tag}')
    print('Cache seeding complete.', flush=True)


if __name__ == '__main__':
    try:
        if sys.argv[1:] == ['--verify']:
            images, packages = caches(ROOT)
            print(f'Local cache verified: {len(images)} images, {len(packages)} packages.')
        elif sys.argv[1:] == ['--prepare']:
            prepare(ROOT)
        elif len(sys.argv) == 2:
            seed(sys.argv[1])
        else:
            raise ValueError('Usage: python3 unoq-cache.py --prepare | --verify | ADB_SERIAL')
    except (OSError, ValueError, KeyError, RuntimeError, tarfile.TarError, subprocess.SubprocessError) as error:
        print(f'Cache error: {error}', file=sys.stderr)
        sys.exit(1)
