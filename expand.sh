#!/bin/sh
# openwrt-nanopi-sd-resize 1.0.9 | NanoPi R3S | BusyBox ash
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077
STATE=/root/.r3s-expand
INIT=/etc/init.d/r3s-expand
LINK=/etc/rc.d/S99r3s-expand
HASH=a4e34e0b3c56a56f6b95f43d7b10b0b649b59f51f374296d68751f972f651566
URL=https://downloads.openwrt.org/releases/25.12.7/targets/rockchip/armv8/openwrt-25.12.7-rockchip-armv8-friendlyarm_nanopi-r3s-ext4-sysupgrade.img.gz
reason=unknown
die() { reason="$*"; echo "STOP: $*" >&2; exit 1; }
num() { case "$1" in ''|*[!0-9]*|0?*) return 1;; esac; }
# Decode little-endian fields byte by byte. A short read must not look like zero.
field() {
    local hex byte reversed
    case "$3" in 1|2|4) ;; *) return 1;; esac
    hex=$(read_hex "$1" "$2" "$3") || return 1
    reversed=
    while [ -n "$hex" ]; do
        byte=${hex%"${hex#??}"}
        reversed=$byte$reversed
        hex=${hex#??}
    done
    echo "$((0x$reversed))"
}
read_hex() {
    local hex
    hex=$(hexdump -v -s "$2" -n "$3" -e '1/1 "%02x"' "$1") || return 1
    case "$hex" in ''|*[!0-9a-f]*) return 1;; esac
    [ "${#hex}" -eq "$(($3*2))" ] || return 1
    printf '%s\n' "$hex"
}
# Arguments are validated block counts: filesystem, partition capacity.
# Only allow a short final group if ext4 stopped exactly on a group boundary.
fs_filled() {
    [ "$1" -eq "$2" ] || {
        [ "$1" -eq "$(( $2 / 32768 * 32768 ))" ] &&
        [ "$(( $2 % 32768 ))" -gt 0 ] && [ "$(( $2 % 32768 ))" -lt 1024 ]
    }
}
geometry() {
    num "$total" && num "$start" && num "$size" && num "$blocks" || return 1
    [ "$total" -le 4294967295 ] && [ "$start" -eq 131072 ] &&
    [ "$size" -ge 212992 ] && [ "$size" -le "$((total-start))" ] &&
    [ "$blocks" -ge 26624 ] && [ "$blocks" -le "$((size/8))" ] || return 1
    tailsec=$((total-start-size))
    target=$(((total-start)/8))
    [ "$target" -gt 65536 ]
}
value_is() {
    local value
    value=$(cat "$1") && [ "$value" = "$2" ]
}
# Leave a pre-dispatch checkpoint on the still-mounted root. Never write to
# that filesystem from stage2. A later boot does not prove that resize succeeded.
boot_token() {
    local token
    token=$(cat /proc/sys/kernel/random/boot_id) || return 1
    [ "${#token}" = 36 ] && printf '%s\n' "$token" |
        grep -Eq '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' || return 1
    printf '%s\n' "$token"
}
checkpoint() {
    local token file line saved
    token=$(boot_token) || return 1
    file=$(mktemp /root/r3s-handoff-109.XXXXXX) || return 1
    line="$token $size $blocks $((size/8))"
    printf '%s\n' "$line" > "$file" && saved=$(cat "$file") &&
    [ "$saved" = "$line" ] || return 1
    echo "Phase: handoff prepared (v1.0.9), ext4 $blocks -> $((size/8)) blocks"
}
handoff_status() {
    local token file saved before capacity sectors
    for file in /root/r3s-handoff-109.* /root/r3s-handoff-108.* /root/r3s-handoff-107.* /root/r3s-handoff-106.* /root/r3s-handoff-105.* /root/r3s-handoff-104.*; do
        [ -f "$file" ] && [ ! -L "$file" ] || continue
        token=$(boot_token) || die 'Cannot read current boot ID'
        read -r saved sectors before capacity < "$file" || die 'Unreadable handoff record'
        [ "$sectors" = "$size" ] && [ "$capacity" = "$((size/8))" ] || continue
        case "$before" in 26624|32768) ;; *) continue;; esac
        if [ "$saved" = "$token" ]; then
            die 'Handoff prepared during this boot. Do not retry or disconnect power.'
        fi
        echo "Phase: router restarted after handoff preparation. Blocks: before $before, now $blocks, capacity $capacity."
        [ "$before" != "$blocks" ] || die 'No ext4 growth after handoff. Save diagnostics. Do not retry.'
    done
}
mbr_ok() {
    [ "$(field "$drive" 510 2)" = 43605 ] &&
    [ "$(field "$drive" 450 1)" = 131 ] && [ "$(field "$drive" 466 1)" = 131 ] &&
    [ "$(field "$drive" 454 4)" = 65536 ] && [ "$(field "$drive" 458 4)" = 32768 ] &&
    [ "$(field "$drive" 470 4)" = "$start" ] && [ "$(field "$drive" 474 4)" = "$1" ] &&
    [ "$(read_hex "$drive" 478 32)" = 0000000000000000000000000000000000000000000000000000000000000000 ] ||
        return 1
    signature=$(field "$drive" 440 4) && [ "$signature" -ne 0 ]
}
node_matches() {
    local node node_mm
    [ -b "$1" ] && [ ! -L "$1" ] || return 1
    node=$(ls -ln "$1") || return 1
    node_mm=$(printf '%s\n' "$node" | awk '$1 ~ /^b/ {if ($5 ~ /^[0-9]+,[0-9]+$/) {sub(/,/,":",$5); print $5} else if ($5 ~ /^[0-9]+,$/ && $6 ~ /^[0-9]+$/) {sub(/,$/,"",$5); print $5 ":" $6}}') || return 1
    [ -n "$node_mm" ] && [ "$node_mm" = "$2" ]
}
check_nodes() {
    local disk_mm boot_mm
    disk_mm=$(cat "$base/dev") && boot_mm=$(cat "$base/${disk}p1/dev") &&
    node_matches "$drive" "$disk_mm" && node_matches "${drive}p1" "$boot_mm" &&
    node_matches "$dev" "$mm" || die 'Device node does not match sysfs'
}
inspect() {
    local canonical
    expanded=no
    [ "$(id -u)" = 0 ] || die root
    value_is /tmp/sysinfo/board_name friendlyarm,nanopi-r3s || die board
    . /etc/openwrt_release
    [ "$DISTRIB_RELEASE/$DISTRIB_TARGET/$DISTRIB_REVISION" = '25.12.7/rockchip/armv8/r33553-be3d18fc70' ] || die firmware
    mm=$(awk '$5=="/" {n++; if ($6 ~ /^rw(,|$)/ && / - ext4 /) d=$3}
        END {if(n!=1 || d !~ /^[0-9]+:[0-9]+$/) exit 1; print d}' /proc/self/mountinfo) ||
        die 'Expected one writable ext4 root'
    sys=$(readlink -f "/sys/dev/block/$mm") || die sysfs
    part=$(basename "$sys")
    echo "$part" | grep -Eq '^mmcblk[0-9]+p2$' || die 'Expected SD partition 2'
    disk=$(basename "$(dirname "$sys")")
    base=/sys/class/block/$disk
    dev=/dev/$part
    drive=/dev/$disk
    [ "$part" = "${disk}p2" ] && [ -b "$dev" ] && [ -b "$drive" ] &&
    canonical=$(readlink -f "$base/$part") && [ "$canonical" = "$sys" ] && value_is "$sys/dev" "$mm" &&
    value_is "$sys/partition" 2 && value_is "$base/device/type" SD &&
    value_is "$base/ro" 0 && value_is "$base/queue/logical_block_size" 512 ||
        die 'Unsupported storage'
    check_nodes
    cid=$(cat "$base/device/cid") || die CID
    [ "${#cid}" = 32 ] && [ "$cid" != 00000000000000000000000000000000 ] &&
    echo "$cid" | grep -Eq '^[0-9a-f]{32}$' || die CID
    set -- "$base"/"$disk"p[0-9]*
    [ "$#" = 2 ] && value_is "$base/${disk}p1/partition" 1 &&
    value_is "$base/${disk}p1/start" 65536 &&
    value_is "$base/${disk}p1/size" 32768 || die 'Unexpected boot partition or partition count'
    total=$(cat "$base/size") && start=$(cat "$sys/start") && size=$(cat "$sys/size") ||
        die 'Cannot read partition geometry'
    mbr_ok "$size" || die 'Unexpected MBR or stale kernel geometry'
    [ "$(field "$dev" 1080 2)" = 61267 ] && [ "$(field "$dev" 1048 4)" = 2 ] &&
    [ "$(field "$dev" 1056 4)" = 32768 ] && [ "$(field "$dev" 1360 4)" = 0 ] ||
        die 'Unexpected ext4 geometry'
    blocks=$(field "$dev" 1028 4) || die 'Cannot read ext4 block count'
    geometry || die 'Invalid capacity, partition or block count'
    raw_uuid=$(read_hex "$dev" 1128 16) && [ "$raw_uuid" != 00000000000000000000000000000000 ] ||
        die 'Missing ext4 UUID'
    sig=$(printf '%08x' "$signature") || die PARTUUID
    awk -v expected="root=partuuid=$sig-02" '{for(i=1;i<=NF;i++) if($i ~ /^root=/) {
        roots++; if(tolower($i)==expected) ok=1
    }} END {exit !(roots==1 && ok)}' /proc/cmdline || die 'PARTUUID changed. Check boot.scr before reboot.'
    echo "SD $drive | sectors $total | partition $dev | free tail $tailsec sectors"
    echo "EXT4: $blocks x 4096 bytes -> up to $target blocks"
    [ "$mode" = --resume ] || handoff_status
    if [ "$tailsec" -lt 2048 ] && fs_filled "$blocks" "$((size/8))"; then
        expanded=yes
        return 0
    fi
    case "$blocks" in 26624|32768) ;; *) die 'Not a fresh 104/128 MiB filesystem';; esac
    [ "$size" = 212992 ] || [ "$tailsec" -lt 2048 ] || die 'Unexpected partial layout'
    if [ "$tailsec" -lt 2048 ]; then
        echo 'Plan: ext4 only. Partition table unchanged.'
    else
        echo 'Plan: grow partition 2, then ext4.'
    fi
    echo 'Layout supported. Expansion requires offline ext4 maintenance.'
}
identity() {
    local info
    info=$(tune2fs -l "$dev") || die 'Cannot read ext4 metadata'
    uuid=$(printf '%s\n' "$info" | awk '/^Filesystem UUID:/{print $3}') || die UUID
    [ "${#uuid}" = 36 ] && echo "$uuid" | grep -Eq '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' &&
    [ "$(printf '%s' "$uuid" | tr -d '-')" = "$raw_uuid" ] || die 'Missing or conflicting ext4 UUID'
    ident="$cid $uuid $total $start $blocks"
}
verify() { echo "$HASH  $1" | sha256sum -c - || die SHA256; }
validate() {
    verify "$img"
    result=$(ubus call system validate_firmware_image "{\"path\":\"$img\"}") || die validation
    [ "$(echo "$result" | jsonfilter -e '@.valid')" = true ] || die "$result"
}
# Only files created by this invocation (or its verified boot hook) are removed.
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
regular() { [ -f "$1" ] && [ ! -L "$1" ]; }
release_state() {
    if [ "$own_link" = yes ]; then
        if ! absent "$LINK"; then
            [ "$(readlink "$LINK")" = ../init.d/r3s-expand ] && rm -f "$LINK" || return 1
        fi
        own_link=no
    fi
    if [ "$own_init" = yes ]; then
        regular "$INIT" && rm -f "$INIT" || return 1
        own_init=no
    fi
    if [ "$own_state" = yes ]; then
        [ -d "$STATE" ] && [ ! -L "$STATE" ] || return 1
        rm -f "$STATE/armed" "$STATE/claim" "$STATE/main.sh" "$STATE/fw.gz" \
            "$STATE/id" "$STATE/size" "$STATE/init" "$STATE/main.sha256" || return 1
        rmdir "$STATE" || return 1
        own_state=no
    fi
}
cleanup() {
    rc=$?
    trap - EXIT HUP INT TERM
    [ "$committed" = no ] || return "$rc"
    if [ "$mounted" = yes ]; then
        umount "$work/boot" || echo 'STOP: Boot partition still mounted' >&2
    fi
    if [ "$rc" != 0 ] && [ "$record" = yes ]; then
        report=$(mktemp /root/r3s-error.XXXXXX) && {
            printf 'Phase: %s\nReason: %s\n' "$phase" "$reason" > "$report"
            if regular "$work/id"; then cat "$work/id" >> "$report"; fi
            echo "Private diagnostic file: $report" >&2
        }
    fi
    release_state || echo 'STOP: Inspect continuation files before retrying' >&2
    if [ "$own_ram" = yes ]; then
        # Quarantine only our unmounted staging directory. Never traverse its contents.
        if [ -d /tmp/root ] && [ ! -L /tmp/root ] &&
           mounts=$(cat /proc/self/mountinfo) &&
           printf '%s\n' "$mounts" | awk '$5 ~ /^\/tmp\/root(\/|$)/ {busy=1} END{exit (!NR || busy)}' &&
           quarantine=$(mktemp -d /tmp/r3s-failed.XXXXXX) &&
           mv /tmp/root "$quarantine/ram"; then
            echo "Inspect failed staging files in $quarantine before rebooting." >&2
        else
            echo 'Temporary RAM root remains. Inspect the error before rebooting.' >&2
        fi
    fi
    rm -f "$work/fw.gz" "$work/id" "$work/expected"
    rmdir "$work/boot" 2>/dev/null
    rmdir "$work" || echo 'Check private work directory' >&2
    return "$rc"
}
boot_hook() {
    cat <<'BOOT'
#!/bin/sh /etc/rc.common
START=99
boot() {
    local state=/root/.r3s-expand log report
    umask 077
    [ -d "$state" ] && [ ! -L "$state" ] || return 1
    [ -f "$state/armed" ] && [ ! -L "$state/armed" ] || return 0
    log=$(mktemp /tmp/r3s-expand-log.XXXXXX) || return 1
    mv "$state/armed" "$state/claim" && sync || return 1
    rm -f /etc/rc.d/S99r3s-expand && sync || return 1
    (
        sleep 20 || exit 1
        if ! (cd "$state" && sha256sum -c main.sha256); then
            echo 'STOP: damaged continuation script'
            report=$(mktemp /root/r3s-error.XXXXXX) &&
                echo 'STOP: damaged continuation script. Inspect saved state.' > "$report"
            sync
            exit 1
        fi
        exec /bin/sh "$state/main.sh" --resume
    ) </dev/null >"$log" 2>&1 &
}
BOOT
}
resume_setup() {
    phase=prepare
    absent "$INIT" && absent "$LINK" || die hook
    mkdir -m 700 "$STATE" || die state
    own_state=yes
    cp "$0" "$STATE/main.sh" && cp "$img" "$STATE/fw.gz" &&
    printf '%s\n' "$ident" > "$STATE/id" &&
    printf '%s  main.sh\n' "$self_hash" > "$STATE/main.sha256" &&
    (cd "$STATE" && sha256sum -c main.sha256) &&
    sh -n "$STATE/main.sh" || die 'Cannot save continuation'
    verify "$STATE/fw.gz"
    boot_hook > "$STATE/init" && sh -n "$STATE/init" &&
    boot_hook > "$work/expected" && cmp "$work/expected" "$STATE/init" &&
    [ -s "$STATE/init" ] && chmod 700 "$STATE/init" || die 'Incomplete boot hook'
    # Hard link within the root filesystem. Never overwrite an existing init file.
    ln "$STATE/init" "$INIT" || die 'Cannot install boot hook'
    own_init=yes
    ln -s ../init.d/r3s-expand "$LINK" || die 'Cannot enable boot hook'
    own_link=yes
    sync && [ -x "$LINK" ] && cmp "$work/expected" "$LINK" &&
    saved_id=$(cat "$STATE/id") && [ "$saved_id" = "$ident" ] || die 'Boot hook verification failed'
}
confirm_resume() {
    [ "$0" = "$STATE/main.sh" ] && [ -d "$STATE" ] && [ ! -L "$STATE" ] &&
    absent "$LINK" && absent "$STATE/armed" && regular "$STATE/claim" &&
    regular "$INIT" && regular "$STATE/init" && cmp "$STATE/init" "$INIT" &&
    regular "$STATE/main.sh" && regular "$STATE/main.sha256" &&
    (cd "$STATE" && sha256sum -c main.sha256) || die 'Invalid continuation'
    phase=resume
    regular "$STATE/id" && regular "$STATE/size" && regular "$STATE/fw.gz" &&
    cp "$STATE/id" "$work/id" && saved_id=$(cat "$work/id") &&
    saved_size=$(cat "$STATE/size") || die 'Cannot read saved identity'
}
# This script, its tools and the state file are preloaded into the stage2 root.
worker() {
    echo '#!/bin/sh' || return 1
    # Use the same completion rule before and after the reboot.
    sed -n '/^fs_filled() {$/,/^}$/p; /^node_matches() {$/,/^}$/p' "$0" || return 1
cat <<'RAM'
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
sys=/sys/class/leds/red:power
lan=/sys/class/leds/green:lan
wan=/sys/class/leds/green:wan
for lamp in "$sys" "$lan" "$wan"; do
    echo none > "$lamp/trigger"
    echo 0 > "$lamp/brightness"
done
finish() {
    if [ "$1" != ok ]; then
        echo "STOP: RAM: $2" >&2
        if [ -c /dev/console ]; then
            echo "STOP: RAM: $2" > /dev/console
        fi
    fi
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
read_state() {
    state=$(cat /expand.info) || return 1
    read -r disk part mm cid uuid size blocks total <<EOF
$state
EOF
    [ "$state" = "$disk $part $mm $cid $uuid $size $blocks $total" ] &&
    [ "$part" = "${disk}p2" ] &&
    printf '%s\n' "$state" | grep -Eq '^mmcblk[0-9]+ mmcblk[0-9]+p2 [0-9]+:[0-9]+ [0-9a-f]{32} [0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12} [1-9][0-9]{0,9} (26624|32768) [1-9][0-9]{0,9}$' || return 1
    [ "$total" -le 4294967295 ] && [ "$size" -le "$((total-131072))" ] &&
    [ "$((total-131072-size))" -lt 2048 ] && [ "$((size/8))" -gt 65536 ] || return 1
    capacity=$((size/8))
    dev=/dev/$part
    base=/sys/class/block/$disk
    partition=$base/$part
}
require_value() {
    value=$(cat "$1") && [ "$value" = "$2" ]
}
offline() {
    detail="device identity or geometry"
    [ -b "$dev" ] && [ ! -L "$dev" ] &&
    require_value "$base/device/type" SD &&
    require_value "$base/device/cid" "$cid" &&
    require_value "$base/size" "$total" &&
    require_value "$base/queue/logical_block_size" 512 &&
    require_value "$base/ro" 0 &&
    require_value "$partition/partition" 2 &&
    require_value "$partition/dev" "$mm" &&
    require_value "$partition/size" "$size" &&
    require_value "$partition/start" 131072 || return 1
    # Match the actual device node to the major:minor checked in sysfs.
    detail="device node number"
    node_matches "$dev" "$mm" || return 1
    detail="partition holders"
    holders=$(ls -1 "$partition/holders") && [ -z "$holders" ] || return 1
    # A detached ext4 mount can remain active after a lazy unmount.
    detail="ext4 still active or sysfs unavailable"
    [ -d /sys/fs/ext4/features ] || return 1
    active=$(ls -1 /sys/fs/ext4) || return 1
    printf '%s\n' "$active" | awk -v p="$part" '
        $0 == "features" {found=1}
        $0 == p {busy=1}
        END {exit (!found || busy)}' || return 1
    detail="RAM root or mountinfo"
    mounts=$(cat /proc/self/mountinfo) || return 1
    printf '%s\n' "$mounts" | awk -v d="$mm" '
        NF < 10 || $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ ||
        $3 !~ /^[0-9]+:[0-9]+$/ || $4 !~ /^\// || $5 !~ /^\// ||
        $(NF-3) != "-" || $3 == d {bad=1; next}
        $5 == "/" {roots++; if ($(NF-2) != "tmpfs") bad=1}
        END {exit (bad || roots != 1)}'
}
metadata() {
    info=$(tune2fs -l "$dev") || return 1
    count=$(printf '%s\n' "$info" | awk -v id="$uuid" '
        /^Filesystem UUID:/ {u++; if (NF!=3 || $3!=id) bad=1}
        /^Block size:/ {s++; if (NF!=3 || $3!=4096) bad=1}
        /^Blocks per group:/ {g++; if (NF!=4 || $4!=32768) bad=1}
        /^Block count:/ {n++; if (NF!=3 || $3 !~ /^[1-9][0-9]*$/ || length($3)>9) bad=1; c=$3}
        END {if (bad || u!=1 || s!=1 || g!=1 || n!=1) exit 1; print c}') || return 1
    case "$1" in
        before) [ "$count" = "$blocks" ];;
        after) fs_filled "$count" "$capacity";;
        *) return 1;;
    esac
}
guard() {
    offline || finish fail "$1: $detail"
    metadata "$2" || finish fail "$1: invalid ext4 identity or geometry"
}
repair() {
    guard "e2fsck $1" "$1"
    e2fsck -fy "$dev"
    rc=$?
    case "$rc" in 0|1) ;; *) finish fail "e2fsck $1: code $rc";; esac
    e2fsck -fn "$dev" || finish fail "e2fsck -fn $1: code $?"
}
read_state || finish fail 'invalid /expand.info'
sleep 3
echo 1 > "$sys/brightness"
repair before
guard resize2fs before
resize2fs "$dev" || finish fail "resize2fs: code $?"
sync || finish fail 'sync after resize2fs'
repair after
guard final after
printf '%s\n' "$info" | grep -q '^Filesystem state: *clean$' || finish fail 'unclean filesystem'
finish ok
RAM
}
stage() {
    [ "$tailsec" -lt 2048 ] || die 'Partition still too small'
    phase=stage
    absent /tmp/root || die 'RAM root already exists'
    . /lib/functions.sh
    . /lib/upgrade/common.sh
    [ "$RAM_ROOT" = /tmp/root ] || die RAM_ROOT
    mkdir -m 700 /tmp/root || die RAM
    own_ram=yes
    mkdir /tmp/root/etc && ln -s /proc/self/mounts /tmp/root/etc/mtab || die RAM
    for bin in /sbin/upgraded /bin/busybox /bin/sh /bin/ash /usr/sbin/e2fsck /usr/sbin/resize2fs /usr/sbin/tune2fs; do
        install_bin "$bin"
        [ -x "/tmp/root$bin" ] || die "$bin"
    done
    # musl ldd resolves dependencies inside the new root without running repairs.
    install_file /usr/bin/ldd
    for bin in /sbin/upgraded /usr/sbin/e2fsck /usr/sbin/resize2fs /usr/sbin/tune2fs; do
        deps=$(chroot /tmp/root /usr/bin/ldd "$bin" 2>&1) || die "Dependencies: $bin"
        case "$deps" in ''|*Error*|*"not found"*) die "Missing RAM library: $bin";; esac
    done
    echo "$disk $part $mm $cid $uuid $size $blocks $total" > /tmp/root/expand.info || die state
    worker > /tmp/root/expand.sh && grep -q '^fs_filled() {' /tmp/root/expand.sh &&
    grep -q '^node_matches() {' /tmp/root/expand.sh &&
    sh -n /tmp/root/expand.sh && chroot /tmp/root /bin/sh -n /expand.sh || die worker
    validate
    # Keep a checked copy of the metadata and firmware in private RAM until handoff.
    phase=handoff
    checkpoint || die 'Cannot save handoff checkpoint'
    release_state || die 'Cannot retire continuation'
    echo 'Going offline. Do not disconnect power.'
    sync || die sync
    # Once dispatched, loss of a ubus reply does not prove rejection.
    # stage2 may already need the RAM tree and image. Never clean up or retry here.
    committed=yes
    ubus call system sysupgrade "{\"prefix\":\"/tmp/root\",\"path\":\"$img\",\"command\":\"/bin/sh /expand.sh\"}" ||
        {
            status=$?
            reason="RAM handoff unconfirmed (ubus status $status). Keep power connected. Do not retry."
            printf 'STOP: %s\n' "$reason" > "$work/handoff.log"
            die "$reason"
        }
}
check_boot() {
    mkdir "$work/boot" || die 'Boot directory'
    mount -t ext4 -o ro,noload "${drive}p1" "$work/boot" || die boot
    mounted=yes
    regular "$work/boot/boot.scr" &&
    echo "88264049d666c934f3784047d87404fe3eb40c8c60970ec3b18a333b9c4055fc  $work/boot/boot.scr" |
        sha256sum -c - || die 'boot.scr differs from the official 25.12.7 EXT4 image'
    umount "$work/boot" || die umount
    mounted=no
}
space_ok() {
    local usage free
    usage=$(df -k "$1") || return 1
    free=$(printf '%s\n' "$usage" | awk 'END{print $4}') || return 1
    num "$free" && [ "$free" -gt "$2" ]
}
confirm_yes() {
    local answer
    while :; do
        printf '\n%s\n  %s%s%s\n%s\n\n' "$rule" "$bold" "$1" "$reset" "$rule" &&
        printf '  %s\n  %s\n\n' "$2" "$3" &&
        printf '  %sYES%s       Продолжить / Continue\n' "$green" "$reset" &&
        printf '  %sNO%s        Отменить / Cancel\n' "$yellow" "$reset" &&
        printf '  %sEnter%s     Отменить / Cancel\n\n' "$yellow" "$reset" &&
        printf '  %s> Ответ / Answer%s: ' "$bold" "$reset" || return 1
        IFS= read -r answer || return 1
        case "$answer" in
            YES) printf '\n'; return 0;;
            ''|[Nn]|[Nn][Oo]) return 1;;
            *)
                printf '\n  %s\n  %s\n' 'Ответ не распознан. Повторите ввод на английской раскладке.' \
                    'Input not recognized. Switch to English and try again.' >&2;;
        esac
    done
}
confirm_backup() {
    local rule bold green yellow reset
    rule='------------------------------------------------------------'
    bold= green= yellow= reset=
    if [ -t 1 ] && [ -z "$NO_COLOR" ]; then
        case "$TERM" in
            xterm*|screen*|tmux*|linux|vt100|ansi*|rxvt*)
                bold=$(printf '\033[1m')
                green=$(printf '\033[1;32m')
                yellow=$(printf '\033[1;33m')
                reset=$(printf '\033[0m');;
        esac
    fi
    printf '\n%s\n  %s%s%s\n\n' "$rule" "$yellow" 'ВНИМАНИЕ / WARNING' "$reset"
    printf '  %s\n' 'Скрипт изменит данные на microSD, автоматически исправит' \
        'ошибки ext4 и перезагрузит роутер. Повреждённые файлы' \
        'могут быть потеряны.'
    printf '\n  %s\n  %s\n' 'The script changes the microSD, repairs ext4 automatically' \
        'and reboots the router. Damaged files may be lost.'
    [ -t 0 ] || die 'Используйте интерактивный терминал SSH / Use an interactive SSH terminal'
    (
        # Some SSH terminals erase only one byte of a multibyte character.
        # If stty lacks iutf8, require a clean new line on malformed input.
        if tty_mode=$(stty -g 2>/dev/null) && [ -n "$tty_mode" ] &&
           stty iutf8 2>/dev/null; then
            trap 'stty "$tty_mode" 2>/dev/null || exit 1' EXIT
        fi
        confirm_yes '[1/2] Резервная копия / Backup' \
            'Копия сохранена вне карты и роутер можно восстановить?' \
            'Backup saved off the card and recovery possible?' &&
        confirm_yes '[2/2] Расширение / Expansion' \
            'Расширить microSD и перезагрузить роутер?' \
            'Expand the SD card and reboot now?'
    ) || die 'Операция отменена / cancelled'
}
main() {
    [ "$#" -le 1 ] || die 'Expected a single mode'
    mode=${1:---check}
    case "$mode" in
      --check|--expand|--resume) ;;
      *) die 'Usage: sh expand.sh [--check | --expand]';;
    esac
    work=/tmp/r3s-expand.lock
    if [ "$mode" != --resume ]; then
        for f in "$work" "$STATE" "$INIT" "$LINK"; do
            absent "$f" || die "Expansion pending or incomplete ($f). Keep power connected. Do not retry."
        done
        inspect
        if [ "$expanded" = yes ]; then echo 'Already expanded.'; return 0; fi
        [ "$mode" != --check ] || return 0
    fi
    [ "$(id -u)" = 0 ] && grep -q ' /tmp tmpfs ' /proc/mounts || die tmpfs
    mkdir -m 700 "$work" || die 'Locked. Check running processes.'
    own_state=no own_init=no own_link=no own_ram=no committed=no mounted=no record=no
    phase=preflight
    trap cleanup EXIT
    trap 'die interrupted' HUP INT TERM
    img=$work/fw.gz
    if [ "$mode" = --resume ]; then
        confirm_resume
        inspect
        identity
        [ "$saved_id" = "$ident" ] && [ "$saved_size" = "$size" ] || die 'Identity or size mismatch'
        [ "$expanded" = no ] || die 'Unexpected completed filesystem during resume'
        rm -f "$STATE/claim" && sync || die 'Cannot consume continuation'
        own_init=yes own_state=yes record=yes
    fi
    grep -Fq 'exec /bin/busybox ash -c "$COMMAND"' /lib/upgrade/stage2 || die stage2
    space_ok /tmp 65536 || die 'Insufficient RAM disk'
    absent /tmp/root || die 'RAM root already exists'
    if [ "$mode" = --resume ]; then
        cp "$STATE/fw.gz" "$img" || die copy
        verify "$img"
        stage
        return
    fi
    for f in "$STATE" "$INIT" "$LINK"; do
        absent "$f" || die "Already exists: $f"
    done
    regular "$0" && sh -n "$0" && digest=$(sha256sum "$0") || die 'Run from a saved file'
    self_hash=${digest%% *}
    space_ok / 32768 || die 'Need 32 MiB free on /'
    initial="$cid $raw_uuid $total $start $size $blocks $sig"
    confirm_backup
    apk update && apk add parted resize2fs tune2fs || die apk
    command -v e2fsck >/dev/null || apk add e2fsprogs || die e2fsck
    for cmd in parted e2fsck resize2fs tune2fs chroot sha256sum jsonfilter cmp; do
        command -v "$cmd" >/dev/null || die "$cmd"
    done
    wget -O "$img" "$URL" || die download
    validate
    inspect
    [ "$expanded" = no ] && [ "$initial" = "$cid $raw_uuid $total $start $size $blocks $sig" ] ||
        die 'Card or filesystem changed during preparation'
    identity
    printf '%s\n' "$ident" > "$work/id" || die state
    record=yes
    if [ "$tailsec" -lt 2048 ]; then stage; return; fi
    check_boot
    resume_setup
    check_nodes
    value_is "$base/device/cid" "$cid" && mbr_ok "$size" &&
    [ "$(printf '%08x' "$signature")" = "$sig" ] || die 'Card or MBR changed before partition growth'
    phase=partition
    echo 'Growing partition 2. First reboot follows.'
    parted -s "$drive" resizepart 2 100% || die 'parted failed. Inspect MBR before retry.'
    sync || die sync
    new=$(field "$drive" 474 4) && num "$new" &&
    mbr_ok "$new" &&
    [ "$new" -gt "$size" ] && [ "$((total-start-new))" -ge 0 ] &&
    [ "$((total-start-new))" -lt 2048 ] || die 'Unexpected new geometry'
    [ -x "$LINK" ] && cmp "$work/expected" "$LINK" &&
    printf '%s\n' "$new" > "$STATE/size" && saved_size=$(cat "$STATE/size") &&
    [ "$saved_size" = "$new" ] && sync && touch "$STATE/armed" && sync || die armed
    phase=reboot
    committed=yes
    reboot || { committed=no; die 'Reboot failed'; }
}
main "$@"
