#!/sbin/sh
# Write the iOS system image into the phone's darwin partition from TWRP, and nowhere else.
#
#   sh /path/on/the/stick/darwin-twrp.sh          every check, then stops      (writes nothing)
#   sh /path/on/the/stick/darwin-twrp.sh write    the checks, the write, the read-back
#
# Next to it: system.apfs (the image), darwin.env (what darwin is on this phone, written by
# darwin/tools/darwin-twrp.py from firmware/BOARD/darwin.json). The rules are darwin-write.py's:
#   - darwin is what darwin.env says, read at the time of the write: its node, its number, its
#     start and size in sysfs and by blockdev, its name, its GPT entry (type and unique GUIDs, first
#     and last LBA, as raw bytes); the logical unit's block size. Anything else: no write.
#   - the image is whole (its size and sha256 are darwin.env's) and lies inside the system part
#     (blocks 0 .. SYSTEM_END - 1): past it is the running kernel's. Anything else: no write.
#   - the write goes to darwin's node only, from block 0, by dd; right before dd its name and size
#     are checked again. Afterwards the blocks are read back and their sha256 has to be the image's.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
IMG=$HERE/system.apfs
die() { echo "darwin-twrp: $*: nothing written" >&2; exit 1; }
say() { echo "darwin-twrp: $*"; }

[ -f "$HERE/darwin.env" ] || die "no darwin.env next to this script"
# NODE UNIT PARTN START SIZE BS SYSTEM_END ENTRY IMAGE_BYTES IMAGE_SHA256
. "$HERE/darwin.env"
[ "${1:-}" = "" ] || [ "${1:-}" = write ] || die "usage: sh $0 [write]"

# ---- darwin is what it was
by_name=
for d in /dev/block/by-name/darwin /dev/block/bootdevice/by-name/darwin; do
	[ -e "$d" ] && by_name=$d && break
done
[ -n "$by_name" ] || die "no by-name/darwin link"
[ "$(readlink -f "$by_name")" = "$NODE" ] || die "$by_name is $(readlink -f "$by_name"), not $NODE"
part=${NODE#/dev/block/}
unit=${UNIT#/dev/block/}
sys=/sys/class/block/$part
[ "$(cat "$sys/partition")" = "$PARTN" ] || die "$part is entry $(cat "$sys/partition"), not $PARTN"
[ "$(cat "$sys/start")" = "$START" ] || die "$part starts at $(cat "$sys/start"), not $START (512-byte units)"
[ "$(cat "$sys/size")" = "$SIZE" ] || die "$part is $(cat "$sys/size") long, not $SIZE (512-byte units)"
name=$(grep '^PARTNAME=' "$sys/uevent" | cut -d= -f2)
[ "$name" = darwin ] || die "$part is named '$name', not darwin"
[ "$(blockdev --getsize64 "$NODE")" = "$((SIZE * 512))" ] || die "$NODE is not $((SIZE * 512)) bytes by blockdev"
[ "$(blockdev --getss "$UNIT")" = "$BS" ] || die "$UNIT does not have blocks of $BS"
case "$(readlink -f "/sys/class/block/$unit/device")" in
*ufshc*) ;;
*) die "$unit is not a logical unit of the UFS controller" ;;
esac
# its GPT entry: the header (LBA 1) says where the table is and how long an entry is
hex() { od -An -tx1 -v | tr -d ' \n'; }
le() {  # the little-endian number of hex bytes $1
	h=$1 n=0 i=${#1}
	while [ "$i" -gt 0 ]; do
		i=$((i - 2))
		n=$((n * 256 + 0x$(echo "$h" | cut -c$((i + 1))-$((i + 2)))))
	done
	echo $n
}
header=$(dd if="$UNIT" bs="$BS" skip=1 count=1 2>/dev/null | hex)
[ "$(echo "$header" | cut -c1-16)" = 4546492050415254 ] || die "no GPT header in LBA 1 of $UNIT"
table=$(le "$(echo "$header" | cut -c145-160)")       # bytes 72..79: the table's LBA
entry_size=$(le "$(echo "$header" | cut -c169-176)")  # bytes 84..87
[ "$entry_size" = 128 ] || die "GPT entries of $entry_size bytes"
got=$(dd if="$UNIT" bs=128 skip=$((table * BS / 128 + PARTN - 1)) count=1 2>/dev/null | hex | cut -c1-96)
[ "$got" = "$ENTRY" ] || die "GPT entry $PARTN of $UNIT is not darwin's (GUIDs and LBAs): $got"
say "darwin is $NODE, entry $PARTN of $UNIT, $((SIZE * 512)) bytes: as darwin.env says"

# ---- the image is whole and fits the system part
[ -f "$IMG" ] || die "no system.apfs next to this script"
bytes=$(stat -c %s "$IMG")
[ "$bytes" = "$IMAGE_BYTES" ] || die "system.apfs is $bytes bytes, not $IMAGE_BYTES"
[ $((bytes % BS)) = 0 ] || die "system.apfs is not whole blocks of $BS"
count=$((bytes / BS))
[ "$count" -le "$SYSTEM_END" ] || die "system.apfs is $count blocks: past the system part ($SYSTEM_END)"
say "the image's sha256 (a few minutes) ..."
sum=$(sha256sum "$IMG" | cut -d' ' -f1)
[ "$sum" = "$IMAGE_SHA256" ] || die "system.apfs's sha256 is $sum, not $IMAGE_SHA256"
say "system.apfs: $count blocks, sha256 as darwin.env says"

if [ "${1:-}" != write ]; then
	say "every check passed; 'sh $0 write' writes it"
	exit 0
fi

# ---- the write: the node checked again right before dd
[ "$(readlink -f "$by_name")" = "$NODE" ] && [ "$(blockdev --getsize64 "$NODE")" = "$((SIZE * 512))" ] ||
	die "darwin changed under us"
say "writing $count blocks into $NODE ..."
dd if="$IMG" of="$NODE" bs=$((BS * 256)) conv=fsync || { echo "darwin-twrp: dd failed: darwin is half written" >&2; exit 1; }
sync
echo 3 > /proc/sys/vm/drop_caches
say "reading it back ..."
back=$(dd if="$NODE" bs="$BS" count="$count" 2>/dev/null | sha256sum | cut -d' ' -f1)
if [ "$back" != "$IMAGE_SHA256" ]; then
	echo "darwin-twrp: READ BACK $back, NOT THE IMAGE'S $IMAGE_SHA256" >&2
	exit 1
fi
say "written and read back the same: done"
