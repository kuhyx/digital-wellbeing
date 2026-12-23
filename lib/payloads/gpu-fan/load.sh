#!/bin/bash
# Builds gpu-fan.c for the running kernel (once per kernel) and loads it.
# Fails when anything is unknown; the card's fans then stay automatic.

set -euo pipefail

SOURCE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KERNEL="$(uname -r)"
readonly SOURCE KERNEL
readonly CACHE="/var/cache/gpu-fan/$KERNEL"
readonly BTF="/sys/kernel/btf/nouveau"
# The commands in gpu-fan.c belong to this firmware.
readonly FIRMWARE="570.144"
# RTX 3090. Another card has other fans and temperature policies.
readonly CARD="0x2204"

die() {
	echo "gpu-fan: $*; the graphics card's fans stay automatic" >&2
	exit 1
}

# offset <struct> <member declaration, as a regex>
offset() {
	local found
	found="$(pahole --btf_base=/sys/kernel/btf/vmlinux -C "$1" "$BTF" |
		sed -nE "s|^.*[[:space:]]$2;[[:space:]]+/\*[[:space:]]+([0-9]+)[[:space:]].*|\1|p")"
	[[ $found =~ ^[0-9]+$ ]] || die "no single '$2' in nouveau's $1"
	echo "$found"
}

offsets() {
	local name struct member value
	echo "#define PCI_ID $CARD"
	while read -r name struct member; do
		value="$(offset "$struct" "$member")"
		echo "#define $name $value"
	done <<'EOF'
DRM_NVKM nouveau_drm struct nvkm_device \* +nvkm
DEVICE_GSP nvkm_device struct nvkm_gsp \* +gsp
GSP_RUNNING nvkm_gsp bool +running
GSP_DEVICE nvkm_gsp struct nvkm_gsp_device +device
GSP_DEVICE_SUBDEVICE nvkm_gsp_device struct nvkm_gsp_object +subdevice
GSP_CLIENT_GSP nvkm_gsp_client struct nvkm_gsp \* +gsp
GSP_RM nvkm_gsp struct nvkm_rm \* +rm
RM_API nvkm_rm const struct nvkm_rm_api +\* +api
API_CTRL nvkm_rm_api const struct nvkm_rm_api_ctrl +\* +ctrl
EOF
}

[[ ! -d /sys/module/gpu_fan ]] || exit 0
[[ $EUID -eq 0 ]] || die "needs root"
firmware=""
for ((i = 0; i < 20; i++)); do # at boot nouveau may still be loading
	firmware="$(journalctl -k -b --no-pager -o cat -g 'gsp: RM version')" && break
	sleep 1
done
[[ $firmware == *": $FIRMWARE" ]] || die "the card's firmware is '$firmware', not $FIRMWARE"
[[ -r $BTF ]] || die "nouveau is not loaded"
grep -qx "$CARD" /sys/bus/pci/drivers/nouveau/0000:*/device || die "no RTX 3090 under nouveau"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
offsets >"$work/offsets.h"
cp "$SOURCE/gpu-fan.c" "$SOURCE/Makefile" "$work"
if ! cmp -s "$work/offsets.h" "$CACHE/offsets.h" || ! cmp -s "$work/gpu-fan.c" "$CACHE/gpu-fan.c" ||
	[[ ! -f $CACHE/gpu-fan.ko ]]; then
	make -s -C "/usr/lib/modules/$KERNEL/build" "M=$work" modules >"$work/log" 2>&1 || {
		tail -n 20 "$work/log" >&2
		die "the build failed"
	}
	rm -rf /var/cache/gpu-fan
	mkdir -p "$CACHE"
	cp "$work/offsets.h" "$work/gpu-fan.c" "$work/gpu-fan.ko" "$CACHE"
fi
insmod "$CACHE/gpu-fan.ko" || die "the module did not load"
