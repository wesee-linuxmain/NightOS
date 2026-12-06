#!/usr/bin/env bash
# NightOS - build completa come root reale.
#
# Serve quando la user namespace con il range subuid non e' disponibile
# (per esempio in un sandbox con NoNewPrivs=1, dove newuidmap non puo'
# scrivere la mappa). Come root reale mmdebstrap usa --mode=root, i
# maintainer script girano nel chroot e i proprietari dei pacchetti sono
# applicati direttamente.
#
# Esecuzione:  sudo scripts/build-as-root.sh
# Lo script non installa nulla sull'host: lavora in BUILD_ROOT e in dist/.
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"

if [ "$(id -u)" != 0 ]; then
  printf 'build-as-root: richiede privilegi di root\n' >&2
  exit 1
fi

OWNER=$(stat -c %U "$PROJECT_DIR")
GROUP=$(stat -c %G "$PROJECT_DIR")
export NIGHTOS_ROOT_BUILD=1
export PATH="$PROJECT_DIR/tools/root/usr/bin:$PROJECT_DIR/tools/root/usr/sbin:$PATH:/usr/sbin:/sbin"
if [ -d "$PROJECT_DIR/tools/root/usr/lib/x86_64-linux-gnu" ]; then
  export LD_LIBRARY_PATH="$PROJECT_DIR/tools/root/usr/lib/x86_64-linux-gnu:$PROJECT_DIR/tools/root/lib/x86_64-linux-gnu${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi

LOG="$PROJECT_DIR/logs/root-build.log"
mkdir -p "$PROJECT_DIR/logs"
: > "$LOG"
chmod 0644 "$LOG"
exec > >(tee -a "$LOG") 2>&1

restore_owner() {
  chown -R "$OWNER:$GROUP" "$PROJECT_DIR/dist" "$PROJECT_DIR/logs" 2>/dev/null || true
  # i collegamenti di build restano dell'utente; i target in /var/tmp sono
  # root-owned perche' il rootfs deve conservare gli uid/gid definitivi.
  chown -h "$OWNER:$GROUP" "$PROJECT_DIR"/build/* 2>/dev/null || true
}
trap restore_owner EXIT

log() { printf '\033[1;35m[root-build]\033[0m %s\n' "$*"; }

log "rootfs fresco (mmdebstrap --mode=root)"
./scripts/build.sh rootfs --force
log "configurazione"
./scripts/build.sh configure
log "initramfs"
./scripts/build.sh initramfs
log "squashfs"
./scripts/build.sh squashfs
log "immagine USB"
./scripts/build.sh image
log "ISO"
./scripts/build.sh iso
log "verifica"
./scripts/build.sh verify

log "checksum degli artefatti finali"
. "$PROJECT_DIR/scripts/lib/config.sh"
nightos_config_load
(
  cd "$NIGHTOS_DIST"
  sha256sum "$ARTIFACT_ISO_NAME" "$ARTIFACT_IMAGE_NAME" > "SHA256SUMS-${NIGHTOS_VERSION}"
)
log "completato"
