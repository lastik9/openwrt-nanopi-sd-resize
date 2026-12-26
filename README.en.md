# openwrt-nanopi-sd-resize

[Русский](README.md) · **English**

Grow the ext4 root filesystem on a NanoPi R3S / R3S-LTS over SSH. Leave the microSD in the board after flashing OpenWrt. The script detects the card capacity, grows partition 2 and runs offline filesystem maintenance from RAM.

> [!WARNING]
> Stable release [v1.0.0](https://github.com/lastik9/openwrt-nanopi-sd-resize/releases/tag/v1.0.0). One automated run succeeded on a 16 GB microSD card. Start with a spare card. Failure may require reflashing.

| Configuration | Status |
|---|---|
| OpenWrt 25.12.7 EXT4, rockchip/armv8, r33553-be3d18fc70 | Target build |
| 16 GB microSD | The script grew ext4 from 104 MiB to 3,873,152 blocks of 4096 bytes each. After boot, the filesystem state was `clean` and `df -h /` reported 14.5 GiB available |
| 32 GB microSD | Manual procedure on NanoPi R3S-LTS. LuCI reported 29.37 GiB, up from 98.3 MiB |
| Other capacities | Calculated from sector count, unverified on hardware |
| SquashFS, eMMC, USB, GPT or extra partitions | Unsupported |

## Contents

- [Why expand](#why)
- [Preparation](#prepare)
  - [Backup](#backup)
  - [Read-only check](#check)
- [Run](#run)
- [Indicators and verification](#result)
- [How it works](#how)
- [Recovery](#recovery)

<a id="why"></a>
## Why expand

A raw image written with balenaEtcher leaves most of the card unallocated. Compare the partitions in `cat /proc/partitions` with usable filesystem space in `df -h /`. Filesystem metadata uses some of the capacity.

<a id="prepare"></a>
## Preparation

1. Select the [official R3S EXT4 image](https://firmware-selector.openwrt.org/?id=friendlyarm_nanopi-r3s&target=rockchip%2Farmv8&version=25.12.7). Flashing erases the card.
2. Boot from microSD with stable power, internet access on the router and physical access for recovery.
3. In Windows PowerShell or a macOS / Linux terminal, use `ssh root@ROUTER_IP` with your router address. Run commands on OpenWrt unless stated otherwise.

<a id="backup"></a>
### Backup

```sh
sysupgrade -b /tmp/nanopi-backup.tar.gz
```

On your computer, use `scp -O root@ROUTER_IP:/tmp/nanopi-backup.tar.gz .` in another terminal. Verify the archive and keep it private. It contains configuration and may contain keys. Back up other data separately. Files in `/tmp` disappear on reboot.

<a id="check"></a>
### Read-only check

```sh
wget -O /tmp/expand.sh https://raw.githubusercontent.com/lastik9/openwrt-nanopi-sd-resize/v1.0.0/expand.sh &&
echo '1412c5d9233efc83ea7c57328b5f0946d787e2e4c3fa611b107213eeb9877bd3  /tmp/expand.sh' | sha256sum -c - &&
sh /tmp/expand.sh --check
```

The download goes to RAM. Check mode only reads the disk layout and filesystem parameters. It installs nothing and does not reboot. Stop on a checksum mismatch. If you see `Already expanded`, no further action is needed.

<a id="run"></a>
## Run

After a successful check, during the same boot, run

```sh
sh /tmp/expand.sh --expand
```

Type `EXPAND` to confirm. Keep over 32 MiB free on root and 64 MiB free in /tmp. The script installs tools via apk and downloads a SHA256-checked firmware image for OpenWrt validation. Expect network and SSH interruptions and up to two reboots. Allow automatic continuation after the first reboot. Keep power connected.

<a id="result"></a>
## Indicators and verification

| R3S-LTS LEDs | Meaning |
|---|---|
| Steady SYS | Filesystem maintenance |
| LAN and WAN steady for 20 seconds with SYS off | RAM checks passed |
| SYS flashing for about 20 seconds | Failure. Inspect after boot |

**After the second reboot, reconnect via SSH.** If the partition was already expanded, there may be only one reboot. Copy the entire block and paste it into the terminal as is. It detects the root partition automatically.

```sh
df -h /
cat /proc/partitions
root_id=$(awk '$5 == "/" && / - ext4 / {id=$3; n++} END {if (n==1) print id}' /proc/self/mountinfo)
part=$(awk -v id="$root_id" '($1 ":" $2) == id && $4 ~ /^mmcblk[0-9]+p2$/ {print $4}' /proc/partitions)
if [ -n "$part" ] && [ -b "/dev/$part" ]; then
    echo "Root: /dev/$part"
    tune2fs -l "/dev/$part" | grep -E 'Block count|Block size|Filesystem state'
else
    echo "STOP: Cannot identify the ext4 root partition"
fi
```

**Check the result.** In the row mounted on `/`, look at `Size` (total space) and `Available` (free space). On the 16 GB test card, the size grew from `98.3M` to `14.6G` with `14.5G` available. Other cards will show different values. You can also see disk space in LuCI under **Status → Overview → Storage → Disk space**.

If the size is close to the card capacity and `Filesystem state` shows `clean`, **you're done**.

If the size is still around 100 MiB, you see errors, SYS flashed to signal failure, or `Filesystem state` is missing or differs from `clean`, save the output and see [Troubleshooting and recovery](#recovery).

<a id="how"></a>
## How it works

The script identifies the disk from the root mount, checks for a two-partition MBR layout with 512-byte sectors, partition 2 starting at 64 MiB and an initial 104 or 128 MiB ext4 filesystem. It skips partition growth if already done.

Before invoking `parted`, the script checks boot.scr for dynamic PARTUUID discovery. The MBR signature may change. A one-shot boot script checks the card CID, filesystem UUID and geometry. Growth may overwrite data in unallocated space.

OpenWrt stage2 runs a custom RAM command instead of the firmware writer. The worker checks that root is offline, runs `e2fsck -fy`, verifies, runs `resize2fs`, then repairs and verifies again. Automatic repairs can change or discard damaged files. The size check allows a partial last group under 128 MiB.

<a id="recovery"></a>
## Recovery

- Save any `STOP` message. If continuation fails after the first boot, inspect `cat /tmp/r3s-expand.log` before rebooting again. This log does not persist the final RAM stage.
- Check partition sizes and `df -h /`. Never repair mounted ext4, bypass guards or invoke `--resume` manually.
- If boot fails, preserve the affected card for recovery. Flash the official image onto a spare card and restore configuration in LuCI.
- Normal sysupgrade may replace the partition layout. Back up before updating and verify space afterwards.
