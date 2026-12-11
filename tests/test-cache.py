import hashlib
import importlib.util
import json
import pathlib
import shutil
import tarfile
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('cache', pathlib.Path(__file__).resolve().parents[1] / 'unoq-cache.py')
cache = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cache)


class CacheTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = pathlib.Path(self.temp.name)
        directory = self.root / 'image-cache'
        directory.mkdir()
        (directory / 'image.tar').write_bytes(b'image')
        self.item = {'file': 'image.tar', 'image': 'example/image:1',
                     'image_id': 'sha256:' + 'a' * 64, 'bytes': 5,
                     'sha256': hashlib.sha256(b'image').hexdigest()}
        self.manifest()

    def manifest(self):
        (self.root / 'image-cache/manifest.json').write_text(json.dumps(
            {'architecture': 'linux/arm64', 'images': [self.item]}))

    def test_prepare_from_release_and_reuse(self):
        with tempfile.TemporaryDirectory() as tmp:
            clone = pathlib.Path(tmp)
            spec = clone / 'cache-spec'
            spec.mkdir()
            shutil.copy(self.root / 'image-cache/manifest.json', spec)
            package = self.root / 'test.deb'
            package.write_bytes(b'package')
            digest = hashlib.sha256(package.read_bytes()).hexdigest()
            (spec / 'SHA256SUMS').write_text(f'{digest}  test.deb\n')
            (spec / 'arduino-packages').write_text('')
            with tarfile.open(self.root / 'packages.tar', 'w') as archive:
                archive.add(package, arcname=package.name)

            def download(args, **kwargs):
                asset = args[-1].split('/')[-1]
                source = self.root / ('image-cache' if asset == 'image.tar' else '') / asset
                shutil.copyfile(source, args[-2])

            with patch.object(cache, 'release_base', return_value='https://example.test'), patch.object(cache.subprocess, 'run', side_effect=download) as fetch:
                cache.prepare(clone)
                cache.prepare(clone)
                self.assertEqual(fetch.call_count, 2)

    def test_missing_cache(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(cache.caches(pathlib.Path(directory)), ([], []))

    def test_corrupt_cache_stops_before_adb(self):
        (self.root / 'image-cache/image.tar').write_bytes(b'corrupt')
        with patch.object(cache, 'remote') as remote:
            with self.assertRaisesRegex(ValueError, 'checksum mismatch'):
                cache.seed('serial', self.root)
            remote.assert_not_called()

    def test_unsafe_filename(self):
        self.item['file'] = '../outside.tar'
        self.manifest()
        with self.assertRaisesRegex(ValueError, 'Unsafe'):
            cache.caches(self.root)

    def test_bad_package_hash(self):
        directory = self.root / 'package-cache'
        directory.mkdir()
        (directory / 'one.deb').write_bytes(b'package')
        (directory / 'SHA256SUMS').write_text('0' * 64 + '  one.deb\n')
        with self.assertRaisesRegex(ValueError, 'checksum mismatch'):
            cache.caches(self.root)

    def test_existing_image_skips_load(self):
        with patch.object(cache, 'remote', side_effect=['', self.item['image_id'], '9000000']) as remote:
            cache.seed('serial', self.root)
            self.assertFalse(any('docker image load' in c.args[1] for c in remote.call_args_list))

    def test_load_stream_is_locked_and_id_verified(self):
        with patch.object(cache, 'remote', side_effect=['', '', '9000000', '', self.item['image_id']]) as remote:
            cache.seed('serial', self.root)
            load = remote.call_args_list[3]
            self.assertEqual(load.args[1], 'docker image load')
            self.assertTrue(load.kwargs['locked'])
            self.assertIn('stdin', load.kwargs)

    def test_low_space_stops_before_load(self):
        with patch.object(cache, 'remote', side_effect=['', '', '100']) as remote:
            with self.assertRaisesRegex(RuntimeError, 'headroom'):
                cache.seed('serial', self.root)
            self.assertEqual(remote.call_count, 3)

    def test_wrong_loaded_id_fails(self):
        with patch.object(cache, 'remote', side_effect=['', '', '9000000', '', 'wrong']):
            with self.assertRaisesRegex(RuntimeError, 'ID mismatch'):
                cache.seed('serial', self.root)

    def test_package_install_is_locked(self):
        directory = self.root / 'package-cache'
        directory.mkdir()
        (directory / 'one.deb').write_bytes(b'package')
        (directory / 'SHA256SUMS').write_text(hashlib.sha256(b'package').hexdigest() + '  one.deb\n')
        with patch.object(cache, 'remote', side_effect=['', '', self.item['image_id'], '9000000', '/home/arduino/.unoq-cache.abc', '', '']) as remote, patch.object(cache.subprocess, 'run'):
            cache.seed('serial', self.root)
            install = remote.call_args_list[5]
            self.assertTrue(install.kwargs['locked'])
            self.assertIn('sha256sum -c', install.args[1])
            self.assertIn('/var/cache/apt/archives', install.args[1])

    def test_existing_packages_skip_usb(self):
        directory = self.root / 'package-cache'
        directory.mkdir()
        (directory / 'one.deb').write_bytes(b'package')
        checksums = hashlib.sha256(b'package').hexdigest() + '  one.deb\n'
        (directory / 'SHA256SUMS').write_text(checksums)
        with patch.object(cache, 'remote', side_effect=['', checksums, self.item['image_id'], '9000000']), patch.object(cache.subprocess, 'run') as run:
            cache.seed('serial', self.root)
            run.assert_not_called()

    def test_package_copy_retries_without_reinstalling(self):
        directory = self.root / 'package-cache'
        directory.mkdir()
        (directory / 'one.deb').write_bytes(b'package')
        (directory / 'SHA256SUMS').write_text(hashlib.sha256(b'package').hexdigest() + '  one.deb\n')
        with patch.object(cache, 'remote', side_effect=['', '', self.item['image_id'], '9000000', '/home/arduino/.unoq-cache.abc', '', '']) as remote, patch.object(cache.subprocess, 'run', side_effect=[cache.subprocess.CalledProcessError(1, 'adb'), None]) as run, patch.object(cache.time, 'sleep'):
            cache.seed('serial', self.root)
            self.assertEqual(run.call_count, 2)
            self.assertEqual(sum('sudo -S' in call.args[1] for call in remote.call_args_list), 1)


if __name__ == '__main__':
    unittest.main()
