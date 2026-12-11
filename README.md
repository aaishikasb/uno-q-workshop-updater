# UNO Q Event Batch Provisioner

Name Arduino UNO Q boards, configure Wi-Fi and a shared password, and update Arduino Linux over USB. The Mac downloads a cache once and reuses it across batches. Each board needs internet access for newer or missing packages and images.

## Run a batch

Use a Mac with Python 3, Git, and USB data cables or a powered hub. Boards must boot Arduino Linux, expose ADB, and have internet access during setup. Allow at least 5 GB free on the Mac for cache preparation.

1. From the cloned repository, install ADB and create the credentials file.

   ```sh
   brew install android-platform-tools
   install -m 600 .env.example .env
   ```

2. Edit `.env`. Set `UNOQ_WIFI_SSID`, `UNOQ_WIFI_PASSWORD`, and `UNOQ_DEFAULT_PASSWORD`. The scripts source this file as Bash and copy it to each target with mode 0600. Keep it private.

3. Run the batch command with the number of boards.

   ```sh
   ./uno-q.sh 5
   ```

4. At the naming prompt, enter a pattern such as `SCL.UNOQxxx`. Plug in one board at a time, label it when its serial and name appear, and leave it connected. Keep unrelated ADB devices disconnected. The example assigns `SCL.UNOQ001` through `SCL.UNOQ005`. Provisioning starts automatically when the count is reached.

5. Read the per-board results. After a successful update, reboot each board and check its hostname, Wi-Fi, running kernel, and the `arduino-app-cli` and `arduino-router` services. Allow a minute for Wi-Fi. Run the workshop app on the first board before provisioning the rest.

## Repeat runs

| Task | Command |
| --- | --- |
| Download the cache before the event | `python3 unoq-cache.py --prepare` |
| Number the next five boards 006–010 | Disconnect the previous batch, then run `UNOQ_NAME_START=6 ./uno-q.sh 5` with the same pattern |
| Retry the enrolled batch | Reconnect its boards and run `./uno-q-update.sh` |
| Update enrolled boards and keep their settings | `./uno-q-bulk-update.sh` |

A USB timeout can leave an update running on the board. Wait for package and image operations to finish before retrying or rebooting.

## Publish the cache

Before sharing the clone URL, publish the baseline cache to the repository’s GitHub Releases. From the maintainer checkout with the complete cache, run:

```sh
python3 unoq-cache.py --verify
(cd package-cache && tar -cf ../packages.tar *.deb)
gh release create unoq-cache-v1 image-cache/*.tar packages.tar --title "UNO Q provisioning cache v1" --notes "ARM64 packages and images"
```
