#!/usr/bin/env bash
# NightOS - applica la configurazione al rootfs appena creato.
# Eseguito DENTRO la user namespace di build (build.sh configure): monta i
# filesystem necessari e lancia configure-rootfs.sh nel chroot.
set -Eeuo pipefail

BUILD_ROOT="${BUILD_ROOT:-/var/tmp/nightos-build}"
ROOTFS="$BUILD_ROOT/rootfs"
INPUTS="$BUILD_ROOT/inputs"
CONFIG_DIR="$ROOTFS/tmp/nightos-config"
# La versione della distribuzione arriva dalla configurazione centrale: senza,
# /etc/nightos-release resterebbe fermo alla versione scritta nello script e
# l'aggiornatore A/B non vedrebbe mai una release piu' recente.
if [ -r "$INPUTS/config/build.conf" ]; then
  . "$INPUTS/config/build.conf"
fi
# La versione deve arrivare da config/build.conf (sorgente unica): un fallback
# fisso qui produrrebbe immagini con metadati vecchi dopo un bump di release.
NIGHTOS_VERSION="${NIGHTOS_VERSION:?manca NIGHTOS_VERSION in config/build.conf}"
NIGHTOS_SOURCE_DATE="${NIGHTOS_SOURCE_DATE:-2026-12-05T00:00:00Z}"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1796428800}"
LIBREWOLF_VERSION="${LIBREWOLF_VERSION:-161.0-1}"
export NIGHTOS_SOURCE_DATE SOURCE_DATE_EPOCH LIBREWOLF_VERSION

[ -d "$ROOTFS/etc" ] || { printf 'apply-config: rootfs assente (%s)\n' "$ROOTFS" >&2; exit 1; }
[ -d "$INPUTS/config" ] || { printf 'apply-config: input assenti (%s)\n' "$INPUTS" >&2; exit 1; }

cleanup() {
  umount -l "$ROOTFS/dev/pts" 2>/dev/null || true
  umount -l "$ROOTFS/dev"     2>/dev/null || true
  umount -l "$ROOTFS/sys"     2>/dev/null || true
  umount -l "$ROOTFS/proc"    2>/dev/null || true
  rm -rf "$CONFIG_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# configurazione per il chroot: copia fedele dell'albero di input
rm -rf "$CONFIG_DIR"
mkdir -p "$CONFIG_DIR"
cp -a "$INPUTS/config/." "$CONFIG_DIR/"
install -m 0755 "$INPUTS/configure-rootfs.sh" "$CONFIG_DIR/configure-rootfs.sh"

# risoluzione dei nomi per apt/LibreWolf durante la configurazione
if [ -r /etc/resolv.conf ]; then
  cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf"
fi

mkdir -p "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/dev" "$ROOTFS/dev/pts" "$ROOTFS/run"
mount -t proc proc "$ROOTFS/proc"
mount --rbind /sys "$ROOTFS/sys"
mount --rbind /dev "$ROOTFS/dev"
mount --make-rslave "$ROOTFS/sys" 2>/dev/null || true
mount --make-rslave "$ROOTFS/dev" 2>/dev/null || true

chroot "$ROOTFS" /usr/bin/env -i \
  PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  HOME=/root TERM=dumb LC_ALL=C DEBIAN_FRONTEND=noninteractive \
  NIGHTOS_VERSION="$NIGHTOS_VERSION" NIGHTOS_SOURCE_DATE="$NIGHTOS_SOURCE_DATE" \
  SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" LIBREWOLF_VERSION="$LIBREWOLF_VERSION" \
  /bin/bash /tmp/nightos-config/configure-rootfs.sh /tmp/nightos-config
