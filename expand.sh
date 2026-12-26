#!/bin/sh
# openwrt-nanopi-sd-resize 1.0.0 | NanoPi R3S | BusyBox ash
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077
STATE=/root/.r3s-expand
INIT=/etc/init.d/r3s-expand
LINK=/etc/rc.d/S99r3s-expand
HASH=a4e34e0b3c56a56f6b95f43d7b10b0b649b59f51f374296d68751f972f651566
URL=https://downloads.openwrt.org/releases/25.12.7/targets/rockchip/armv8/openwrt-25.12.7-rockchip-armv8-friendlyarm_nanopi-r3s-ext4-sysupgrade.img.gz
die() { echo "STOP: $*" >&2; exit 1; }
num() { case "$1" in ''|*[!0-9]*) return 1;; esac; }
# Raw MBR and ext4 fields. Native little endian on this target.
field() { hexdump -v -s "$2" -n "$3" -e "1/$3 \"%u\"" "$1"; }
geometry() {
    num "$total" && num "$start" && num "$size" && num "$blocks" || return 1
    [ "$total" -le 4294967295 ] && [ "$start" -eq 131072 ] &&
    [ "$size" -ge 212992 ] && [ "$((start+size))" -le "$total" ] &&
    [ "$blocks" -ge 26624 ] && [ "$blocks" -le "$((size/8))" ] || return 1
    tailsec=$((total-start-size))
    target=$(((total-start)/8))
    # ext4 can discard a final group too small for its metadata.
    remain=$((target-blocks))
    [ "$remain" -ge 0 ]
}
inspect() {
    [ "$(id -u)" = 0 ] || die root
    [ "$(cat /tmp/sysinfo/board_name)" = friendlyarm,nanopi-r3s ] || die board
    . /etc/openwrt_release
    [ "$DISTRIB_RELEASE/$DISTRIB_TARGET/$DISTRIB_REVISION" = '25.12.7/rockchip/armv8/r33553-be3d18fc70' ] || die firmware
    mm=$(awk '$5=="/" && $6 ~ /^rw(,|$)/ && / - ext4 / {print $3}' /proc/self/mountinfo)
    [ -n "$mm" ] || die 'Expected writable ext4 root'
    sys=$(readlink -f "/sys/dev/block/$mm") || die sysfs
    part=$(basename "$sys")
    echo "$part" | grep -Eq '^mmcblk[0-9]+p2$' || die 'Expected SD partition 2'
    disk=$(basename "$(dirname "$sys")")
    base=/sys/class/block/$disk
    dev=/dev/$part
    drive=/dev/$disk
    [ "$part" = "${disk}p2" ] && [ -b "$dev" ] && [ -b "$drive" ] &&
    [ "$(cat "$base/device/type")" = SD ] && [ "$(cat "$base/ro")" = 0 ] &&
    [ "$(cat "$base/queue/logical_block_size")" = 512 ] || die 'Unsupported storage'
    cid=$(cat "$base/device/cid") || die CID
    echo "$cid" | grep -Eq '^[0-9a-f]{32}$' || die CID
    set -- "$base"/"$disk"p[0-9]*
    [ "$#" = 2 ] && [ -d "$base/${disk}p1" ] || die 'Expected exactly two partitions'
    total=$(cat "$base/size")
    start=$(cat "$sys/start")
    size=$(cat "$sys/size")
    [ "$(field "$drive" 510 2)" = 43605 ] &&
    [ "$(field "$drive" 450 1)" = 131 ] && [ "$(field "$drive" 466 1)" = 131 ] &&
    [ "$(field "$drive" 454 4)" = 65536 ] && [ "$(field "$drive" 458 4)" = 32768 ] &&
    [ "$(field "$drive" 470 4)" = "$start" ] && [ "$(field "$drive" 474 4)" = "$size" ] &&
    [ "$(field "$drive" 482 1)" = 0 ] && [ "$(field "$drive" 498 1)" = 0 ] || die 'Unexpected MBR or stale kernel geometry'
    [ "$(field "$dev" 1080 2)" = 61267 ] && [ "$(field "$dev" 1048 4)" = 2 ] &&
    [ "$(field "$dev" 1056 4)" = 32768 ] || die 'Unexpected ext4 geometry'
    blocks=$(field "$dev" 1028 4)
    geometry || die 'Invalid capacity, partition or block count'
    echo "SD $drive | sectors $total | partition $dev | free tail $tailsec sectors"
    echo "EXT4: $blocks x 4096 bytes -> up to $target blocks"
    if [ "$tailsec" -lt 2048 ] && [ "$remain" -lt 32768 ]; then
        echo 'Already expanded (less than one block group left).'
        exit 0
    fi
    case "$blocks" in 26624|32768) ;; *) die 'Not a fresh 104/128 MiB filesystem';; esac
    [ "$target" -gt 65536 ] || die 'Card too small'
    [ "$size" = 212992 ] || [ "$tailsec" -lt 2048 ] || die 'Unexpected partial layout'
    sig=$(hexdump -v -s 440 -n 4 -e '1/4 "%08x"' "$drive")
    grep -Eqi "(^| )root=PARTUUID=$sig-02( |$)" /proc/cmdline || die 'PARTUUID changed. Check boot.scr before reboot.'
    echo 'Layout supported. Expansion requires offline ext4 maintenance.'
}
identity() {
    uuid=$(tune2fs -l "$dev" | awk '/^Filesystem UUID:/{print $3}')
    echo "$uuid" | grep -Eq '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' || die UUID
    ident="$cid $uuid $total $start $blocks"
}
verify() { echo "$HASH  $1" | sha256sum -c - || die SHA256; }
validate() {
    verify "$img"
    result=$(ubus call system validate_firmware_image "{\"path\":\"$img\"}") || die validation
    [ "$(echo "$result" | jsonfilter -e '@.valid')" = true ] || die "$result"
}
disarm() {
    rm -f "$LINK" "$INIT" || die disarm
}
resume_setup() {
    mkdir "$STATE" || die state
    cp "$0" "$STATE/main.sh" && cp "$img" "$STATE/fw.gz" &&
    echo "$ident" > "$STATE/id" || die 'Cannot save continuation'
    verify "$STATE/fw.gz"
    cat > "$INIT" <<'BOOT'
#!/bin/sh /etc/rc.common
START=99
boot() {
    rm -f /etc/rc.d/S99r3s-expand || return 1
    [ -f /root/.r3s-expand/armed ] || return 0
    rm -f /root/.r3s-expand/armed || return 1
    sync
    ( sleep 20; /bin/sh /root/.r3s-expand/main.sh --resume ) </dev/null >/tmp/r3s-expand.log 2>&1 &
}
BOOT
    chmod 700 "$INIT" && ln -s ../init.d/r3s-expand "$LINK" || die hook
    sync
}
# This script, its tools and the state file are preloaded into the stage2 root.
worker() {
cat <<'RAM'
#!/bin/sh
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
read -r disk part mm cid uuid size blocks < /expand.info || exit 1
dev=/dev/$part
sys=/sys/class/leds/red:power
lan=/sys/class/leds/green:lan
wan=/sys/class/leds/green:wan
for lamp in "$sys" "$lan" "$wan"; do
    echo none > "$lamp/trigger"
    echo 0 > "$lamp/brightness"
done
finish() {
    sync
    if [ "$1" = ok ]; then
        echo 0 > "$sys/brightness"
        echo 1 > "$lan/brightness"
        echo 1 > "$wan/brightness"
        sleep 20
    else
        for n in 1 2 3 4 5 6 7 8 9 10; do
            echo 1 > "$sys/brightness"; sleep 1
            echo 0 > "$sys/brightness"; sleep 1
        done
    fi
    sync
    reboot -f
    exit 1
}
offline() {
    grep -q ' / tmpfs ' /proc/mounts &&
    [ -d /sys/fs/ext4/features ] && [ -b "$dev" ] &&
    [ ! -e "/sys/fs/ext4/$part" ] &&
    [ "$(cat "/sys/class/block/$part/dev")" = "$mm" ] &&
    [ "$(cat "/sys/class/block/$part/size")" = "$size" ] &&
    [ "$(cat "/sys/class/block/$part/start")" = 131072 ] &&
    [ "$(cat "/sys/class/block/$disk/device/cid")" = "$cid" ] &&
    awk -v d="$mm" '$3==d{busy=1} END{exit (busy || NR==0)}' /proc/self/mountinfo
}
metadata() {
    info=$(tune2fs -l "$dev") || return 1
    echo "$info" | grep -q "^Filesystem UUID: *$uuid$" &&
    echo "$info" | grep -q '^Block size: *4096$' || return 1
    count=$(echo "$info" | awk '/^Block count:/{print $3}')
    case "$count" in ''|*[!0-9]*) return 1;; esac
}
repair() {
    offline || return 1
    e2fsck -fy "$dev"
    case $? in 0|1) ;; *) return 1;; esac
    e2fsck -fn "$dev"
}
sleep 3
offline && metadata && [ "$count" = "$blocks" ] || finish fail
echo 1 > "$sys/brightness"
repair && offline || finish fail
resize2fs "$dev" || finish fail
sync
repair && metadata || finish fail
delta=$((size/8-count))
[ "$count" -gt "$blocks" ] && [ "$delta" -ge 0 ] && [ "$delta" -lt 32768 ] &&
echo "$info" | grep -q '^Filesystem state: *clean$' || finish fail
finish ok
RAM
}
stage() {
    [ "$tailsec" -lt 2048 ] || die 'Partition still too small'
    [ ! -e /tmp/root ] && [ ! -L /tmp/root ] || die 'RAM root already exists'
    . /lib/functions.sh
    . /lib/upgrade/common.sh
    [ "$RAM_ROOT" = /tmp/root ] || die RAM_ROOT
    mkdir -m 700 /tmp/root && mkdir /tmp/root/etc &&
    ln -s /proc/self/mounts /tmp/root/etc/mtab || die RAM
    for bin in /sbin/upgraded /bin/busybox /bin/sh /bin/ash /usr/sbin/e2fsck /usr/sbin/resize2fs /usr/sbin/tune2fs; do
        install_bin "$bin"
        [ -x "/tmp/root$bin" ] || die "$bin"
    done
    echo "$disk $part $mm $cid $uuid $size $blocks" > /tmp/root/expand.info || die state
    worker > /tmp/root/expand.sh && sh -n /tmp/root/expand.sh &&
    chroot /tmp/root /bin/sh -n /expand.sh || die worker
    validate
    if [ "$mode" = --resume ]; then
        disarm
        rm -f "$STATE/main.sh" "$STATE/id" "$STATE/fw.gz"
        rmdir "$STATE" || die 'Unexpected state files'
    fi
    echo 'Going offline. Do not disconnect power.'
    sync
    ubus call system sysupgrade '{"prefix":"/tmp/root","path":"/tmp/r3s-expand.img.gz","command":"/bin/sh /expand.sh"}' || die 'RAM handoff failed'
}
main() {
    mode=${1:---check}
    case "$mode" in
      --check) inspect; return 0;;
      --expand|--resume) ;;
      *) die 'Usage: sh expand.sh [--check | --expand]';;
    esac
    inspect
    mkdir /tmp/r3s-expand.lock || die 'Locked. Check running processes.'
    trap 'rmdir /tmp/r3s-expand.lock 2>/dev/null' EXIT
    img=/tmp/r3s-expand.img.gz
    grep -q ' /tmp tmpfs ' /proc/mounts || die tmpfs
    grep -q 'exec /bin/busybox ash -c "$COMMAND"' /lib/upgrade/stage2 || die stage2
    [ "$(df -k /tmp | awk 'END{print $4}')" -gt 65536 ] || die 'Insufficient RAM disk'
    [ ! -e "$img" ] && [ ! -L "$img" ] || die 'Stale image in tmp. Reboot before retry.'
    if [ "$mode" = --resume ]; then
        [ "$0" = "$STATE/main.sh" ] && [ ! -e "$STATE/armed" ] || die resume
        identity
        [ "$(cat "$STATE/id")" = "$ident" ] || die 'Identity mismatch'
        cp "$STATE/fw.gz" "$img" || die copy
        stage
        return
    fi
    for f in "$STATE" "$INIT" "$LINK" /tmp/root; do
        [ ! -e "$f" ] && [ ! -L "$f" ] || die "Already exists: $f"
    done
    [ -f "$0" ] && sh -n "$0" || die 'Run from a saved file'
    [ "$(df -k / | awk 'END{print $4}')" -gt 32768 ] || die 'Need 32 MiB free on /'
    echo 'Back up externally first. This edits the SD card, auto-repairs ext4 and reboots.'
    printf 'Type EXPAND to proceed: '
    read -r answer && [ "$answer" = EXPAND ] || die cancelled
    apk update && apk add parted resize2fs tune2fs || die apk
    command -v e2fsck >/dev/null || apk add e2fsprogs || die e2fsck
    for cmd in parted e2fsck resize2fs tune2fs chroot sha256sum jsonfilter; do
        command -v "$cmd" >/dev/null || die "$cmd"
    done
    inspect
    identity
    wget -O "$img" "$URL" || die download
    validate
    if [ "$tailsec" -lt 2048 ]; then stage; return; fi
    # Confirm that U-Boot reads the new PARTUUID at boot.
    bootdir=$(mktemp -d /tmp/r3s-boot.XXXXXX) || die mktemp
    mount -t ext4 -o ro,noload "${drive}p1" "$bootdir" || die boot
    ok=no
    dd if="$bootdir/boot.scr" bs=1 skip=72 2>/dev/null | tr '\000' '\n' > "$bootdir.txt"
    grep -Fq 'part uuid ${devtype} ${devnum}:2 uuid' "$bootdir.txt" &&
    grep -Fq 'root=PARTUUID=${uuid}' "$bootdir.txt" && ok=yes
    umount "$bootdir" || die umount
    rmdir "$bootdir"
    rm -f "$bootdir.txt"
    [ "$ok" = yes ] || die 'Dynamic U-Boot PARTUUID not confirmed'
    resume_setup
    echo 'Growing partition 2. First reboot follows.'
    parted -s "$drive" resizepart 2 100% || die 'parted failed. Inspect MBR before retry.'
    sync
    new=$(field "$drive" 474 4)
    num "$new" && [ "$(field "$drive" 470 4)" = "$start" ] &&
    [ "$new" -gt "$size" ] && [ "$((total-start-new))" -ge 0 ] &&
    [ "$((total-start-new))" -lt 2048 ] || die 'Unexpected new geometry'
    touch "$STATE/armed" || die armed
    sync
    reboot
}
main "$@"
