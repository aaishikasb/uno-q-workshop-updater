# UNO Q batch provisioning

This is a Bash/ADB toolset for macOS hosts and Debian-based UNO Q boards. No
package manager or build step. ADB must be installed; host scripts support the
system Bash 3.2. Python 3 prepares and verifies the shared cache and runs regression tests.

Run ./uno-q.sh COUNT for a batch. Read README.md for credentials and cache publication.

Checks:

```bash
bash tests/run.sh
# Also verify local caches before a hardware run:
python3 unoq-cache.py --verify
```

Preserve `.env`, registry files and verified caches. Never print credentials.
Do not overlap remote updates, APT operations or image imports. Remote setup
uses `/tmp/unoq-workshop-setup.lock`. A host disconnect does not prove the remote
update stopped. Do not reboot during package installation.

Arduino CLI can report errors while exiting zero; retain log error detection.
ADB exports an invalid Android TMPDIR on these Debian boards; set TMPDIR=/tmp.
Fresh images may need the exact ALSA backports repair already in unoq-setup.sh.
After updates, verify packages and images, then reboot and check the running
kernel, Wi-Fi and services. Wi-Fi may take a minute to reconnect after boot.
Run `dpkg --audit` through sudo; some board images require root for its lock.
Acquire the setup lock as arduino before invoking sudo inside it; root may be
blocked from opening an existing user-owned lock in `/tmp`.
