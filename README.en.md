# openwrt-nanopi-sd-resize

[Русский](README.md) · **English**

After flashing OpenWrt, only a small part of the microSD is available for the system and packages. This script expands the partition on your NanoPi R3S / R3S-LTS. Leave the card in the router.

**[Stable release v1.0.9](https://github.com/lastik9/openwrt-nanopi-sd-resize/releases/tag/v1.0.9)**

> [!WARNING]
> The script changes the partition layout and automatically repairs filesystem errors. Damaged files may be lost. Save your data on your computer and keep a spare card handy for recovery.

## Contents

- [Compatibility and results](#why)
- [1. Prepare the router](#prepare)
- [2. Save your settings on the computer](#backup)
- [3. Connect over SSH from your computer](#ssh)
- [4. Check the card without changing it](#check)
- [5. Expand the filesystem](#run)
- [6. Check the result](#result)
- [Troubleshooting and recovery](#recovery)
- [How the script works](#how)

<a id="why"></a>
## Compatibility and results

Use the **official OpenWrt 25.12.7 EXT4** image for NanoPi R3S / R3S-LTS (`rockchip/armv8`, build `r33553-be3d18fc70`). Boot from a microSD with two MBR partitions. Other builds, SquashFS, eMMC, USB, GPT and cards with extra partitions are unsupported.

| Card | Test results |
|---|---|
| 16 GB | On a freshly flashed card, a single run of v1.0.3 expanded partition 2 and grew ext4 from 26,624 to 3,873,152 blocks of 4096 bytes each. The root filesystem reached 14.6 GiB with 14.5 GiB free. |
| 32 GB | A single v1.0.4 run on a freshly flashed card grew partition 2 and ext4 from 26,624 to 7,798,784 filesystem blocks of 4096 bytes each. The root filesystem reached 29.4 GiB with 29.3 GiB free. |
| Other capacities | The script calculates the size from the sector count. These cards have not been tested. |

The full automatic process also succeeded on 16 GB with v1.0.6. In v1.0.9 the confirmation prompts were tested locally. Partition growth requires the original `boot.scr` from this image.

**If the partition already fills the card but LuCI still shows about 100 MiB**, start by [connecting over SSH](#ssh). Make sure the previous operation has ended. Keep the existing image. In step 4, look for `Plan: ext4 only. Partition table unchanged.` followed by `Layout supported`. The script skips partition changes. Expect one reboot in this mode.

<a id="prepare"></a>
## 1. Prepare the router

If the router already boots the supported OpenWrt EXT4 build from microSD, skip to [backup](#backup).

1. Copy any files you need from the card to your computer. **Flashing erases the card.**
2. Download the [OpenWrt 25.12.7 EXT4 image for NanoPi R3S](https://downloads.openwrt.org/releases/25.12.7/targets/rockchip/armv8/openwrt-25.12.7-rockchip-armv8-friendlyarm_nanopi-r3s-ext4-sysupgrade.img.gz). In balenaEtcher, select the downloaded file, verify the target microSD and flash it. If Windows offers to format any partitions, select **Cancel**.
3. With the NanoPi powered off, insert the card. Connect your computer to the LAN port and power on the router. Provide internet access for the router and stable power. Stay near the device until the process finishes.
4. Open the router’s web interface (LuCI) on your computer. If you don’t know its address, check **Default gateway** or **Router** in your wired connection settings. When connected directly to the NanoPi, open that address in a browser and confirm you have the right router.

<a id="backup"></a>
## 2. Save your settings on the computer

1. In LuCI, open **System → Backup / Flash Firmware**.
2. Select **Generate archive** and wait for the `.tar.gz` file to download to your computer.
3. Open the archive and check that it contains configuration files. If you cannot open it, stop and make a new backup.

The archive may contain passwords and keys. Keep it private. It backs up settings only. Save personal files and other data on the card separately.

<a id="ssh"></a>
## 3. Connect over SSH from your computer

Choose **one** option for your computer. Copy the command as written. At the “NanoPi address” prompt, enter just the router’s IP address or hostname from the LuCI address bar, without `http://`, `https://`, the port or the path. Press Enter.

**Windows · PowerShell**

```powershell
ssh "root@$(Read-Host 'NanoPi address')"
```

**macOS or Linux · Terminal**

```sh
printf 'NanoPi address: ' && read -r router && [ -n "$router" ] && ssh "root@$router"
```

On your first connection, SSH may ask you to confirm the host key. Once you have verified the key for your NanoPi, type `yes` and press Enter. If prompted for a password, enter the `root` password and press Enter. The password stays hidden as you type.

A prompt like `root@OpenWrt:~#` means you are on the router. Keep this window open. Paste the following commands there, one block at a time. If you cannot connect, see [troubleshooting](#recovery).

<a id="check"></a>
## 4. Check the card without changing it

**On the router over SSH.** Paste the entire block and press Enter. It downloads the script to temporary memory, verifies its SHA256 checksum and checks the card. The check leaves partitions unchanged, installs no packages and does not reboot the router.

```sh
r3s_dir=$(mktemp -d /tmp/r3s-check.XXXXXX) &&
wget -O "$r3s_dir/expand.sh" https://raw.githubusercontent.com/lastik9/openwrt-nanopi-sd-resize/v1.0.9/expand.sh &&
echo "dcff97c6058c5d0e9f303fac80411696021eed1c367b1c1c3828880d70f4dab1  $r3s_dir/expand.sh" | sha256sum -c - &&
sh "$r3s_dir/expand.sh" --check
```

On a freshly flashed card, expect `Plan: grow partition 2, then ext4.` If the plan differs, stop and save the output. Check the last line.

| Message | What to do |
|---|---|
| `Layout supported` | The layout is supported. Continue to step 5. |
| `Already expanded` | The card is already expanded. Skip step 5 and [check the size](#result). |
| `STOP`, download error or checksum error | Stop and save the message. See [Troubleshooting and recovery](#recovery). |

The line `expand.sh: OK` confirms only the checksum. Wait for `Layout supported` before proceeding.

<a id="run"></a>
## 5. Expand the filesystem

**In the same SSH window**, run this command after you see `Layout supported`. If you closed the terminal before starting expansion, reconnected or rebooted the router, repeat [step 4](#check) first.

```sh
[ -n "$r3s_dir" ] &&
echo "dcff97c6058c5d0e9f303fac80411696021eed1c367b1c1c3828880d70f4dab1  $r3s_dir/expand.sh" | sha256sum -c - &&
sh "$r3s_dir/expand.sh" --expand
```

1. Both SSH prompts appear in Russian and English. Type your answer once at `> Ответ / Answer:`.
   - **[1/2] Backup.** Confirm that you have an external backup and can restore the router. Type `YES` and press Enter.
   - **[2/2] Expansion.** To expand the card and reboot, type `YES` again and press Enter.

   The terminal highlights `YES` in green and `NO` and `Enter` in yellow when color is enabled. Use uppercase English letters without spaces. If the question repeats, retype your answer. To cancel either step, type `NO` or press Enter on an empty line.
2. The script installs tools and downloads an OpenWrt image for validation. If you see `STOP`, save the error and go to [troubleshooting](#recovery).
3. **Keep the power connected.** SSH will disconnect. A freshly flashed card normally requires two reboots. The network may briefly return after the first one. The script waits 20 seconds and continues automatically. After SSH disconnects, wait about five minutes and go to step 6. Do not repeat step 5. If the router is still unreachable, give it more time. If the partition already filled the card, only one reboot is needed.

**If you see `RAM handoff unconfirmed`**, OpenWrt did not confirm the request. The router may already be switching to RAM. Keep the power on. Do not reboot manually or retry. Save the message and the `ubus` status. If SSH stays available, run only the [diagnostic commands](#recovery).

<a id="result"></a>
## 6. Check the result

**Open LuCI on your computer.** Under **Status → Overview → Storage**, find **Disk space**. Hover over the bar. The first number shows used space and the second shows total capacity.

Expect about 14–15 GiB of total space on a 16 GB card. If the size is close to the card’s capacity and there were no errors, **you’re done**. You can skip SSH.

**Alternatively, check over SSH.** [Reconnect to the router](#ssh) and run this one command.

```sh
df -h /
```

The `Size` column shows total space and `Available` shows free space. On the 16 GB test card these were `14.6G` and `14.5G`. On the 32 GB card they were `29.4G` and `29.3G`.

| NanoPi R3S-LTS LEDs during expansion | Meaning |
|---|---|
| SYS steady | The script is working on the filesystem. |
| LAN and WAN steady for 20 seconds with SYS off | Checks passed. Wait for the reboot. |
| SYS flashing for about 20 seconds | An error occurred. See [recovery](#recovery) after boot. |

If the size is still around 100 MiB, [check the log](#recovery).

**Optional test.** After boot, repeat only [step 4](#check). The line `Phase: router restarted` means the router rebooted after preparing the RAM handoff. Compare the previous and current block counts. `Already expanded` confirms the size. After expansion, do not return to step 5. If the count did not grow, save the output and see [troubleshooting](#recovery).

<a id="recovery"></a>
## Troubleshooting and recovery

- **`Expansion pending or incomplete`.** Leave power on. Automatic continuation may still be running. Wait five minutes and repeat only the check in step 4. If the message persists or you see `No ext4 growth`, collect diagnostics below. Do not retry expansion or delete files.
- **Cannot connect over SSH.** Check that LuCI opens and verify the address. If Windows cannot find `ssh`, install OpenSSH Client in Windows Optional Features. If SSH reports a changed host key, stop and verify the device identity.
- **Download or SHA256 error in step 4.** Check the router’s internet connection and copy the entire block from the current [step 4](#check) again. Stop if the error persists. Never skip verification.
- **Insufficient space.** The script requires more than 32 MiB free on the root filesystem and more than 64 MiB free in `/tmp`. Do not delete system files to free up space.
- **You see `STOP` or the size did not change.** Save the full message. If automatic continuation failed and the router is reachable, run this block **on the router over SSH** before the next reboot.

```sh
df -h /
cat /proc/partitions
for f in /root/.r3s-expand /etc/init.d/r3s-expand /etc/rc.d/S99r3s-expand /tmp/r3s-expand.lock; do
    if [ -e "$f" ] || [ -L "$f" ]; then echo "PRESENT: $f"; fi
done
for log in /tmp/r3s-expand.lock/handoff.log /tmp/r3s-expand-log.* /root/r3s-error.*; do
    if [ -f "$log" ] && [ ! -L "$log" ]; then
        grep -E '^(STOP:|Phase:|Reason:)' "$log"
    fi
done
```

Save the output. If you see `PRESENT`, leave the listed files in place. Logs in `/tmp` disappear on reboot. Some failures leave a short report in `/root/r3s-error.*`. Keep the full file private because it may contain card identifiers. Errors in the final RAM stage go to the system console and may not persist. If you see `Already exists` or a card identity error, save the messages and leave the state files in place for diagnosis. Do not retry until you understand the cause. Never invoke `--resume` manually or repair a mounted filesystem.

**Router will not boot.** Keep the affected card intact. Flash the same image to a spare card using [step 1](#prepare). In LuCI, open **System → Backup / Flash Firmware → Upload archive…**. Select the archive from step 2 and confirm the restore.

**When updating OpenWrt**, the partition layout may change. Back up your settings first, then check the size and build compatibility after the update.

<a id="how"></a>
## How the script works

1. The script locates the card using the root filesystem. It checks for 512-byte sectors, two MBR partitions, a second partition starting at 64 MiB and an initial ext4 size of 104 or 128 MiB.
2. Before changing the layout, the script checks that the bootloader reads the partition identifier (PARTUUID) at each boot. Then `parted` extends the second partition. This may overwrite data in previously unallocated space. The script skips this step if the partition is already expanded.
3. After the first reboot, the script checks the card and filesystem identifiers and sizes. OpenWrt validates the downloaded image. The script uses `stage2` to run a maintenance command in RAM. It does not install the downloaded firmware.
4. The script checks that the partition is unmounted, runs automatic filesystem repair (`e2fsck -fy`) and performs a read-only check. Then `resize2fs` grows ext4. The script repeats the checks and verifies the size. The size check allows a shortfall of less than 4 MiB only when ext4 ends exactly at a block group boundary.
