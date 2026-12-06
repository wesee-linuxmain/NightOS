#!/usr/bin/env bash
# NightOS - preparazione ambiente di build (senza privilegi di root)
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
. "$PROJECT_DIR/scripts/lib/log.sh"
. "$PROJECT_DIR/scripts/lib/config.sh"
. "$PROJECT_DIR/scripts/lib/deps.sh"
nightos_config_load || { printf 'prepare: configurazione centrale non valida\n' >&2; exit 1; }
TOOLS="$PROJECT_DIR/tools"
CACHE="$TOOLS/cache"
PREFIX="$TOOLS/root"
LOGFILE="$PROJECT_DIR/logs/prepare.log"
mkdir -p "$CACHE" "$PREFIX" "$PROJECT_DIR/logs"
exec > >(tee -a "$LOGFILE") 2>&1

log()  { printf '\033[1;34m[prepare]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[prepare]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[prepare] ERRORE:\033[0m %s\n' "$*" >&2; exit 1; }

log "progetto: $PROJECT_DIR"

# ---------------------------------------------------------------- 1. spazio
AVAIL_GB=$(df -BG --output=avail "$PROJECT_DIR" | tail -1 | tr -dc '0-9')
log "spazio libero: ${AVAIL_GB} GiB"
[ "$AVAIL_GB" -ge "$BUILD_MIN_FREE_GB" ] || die "servono almeno ${BUILD_MIN_FREE_GB} GiB liberi"

# ---------------------------------------------------------------- 2. tool host
log "verifica strumenti del sistema host (config/build.conf: REQUIRED_TOOLS)"
deps_check "$REQUIRED_TOOLS" "host" || die "installare gli strumenti indicati sopra"
if command -v qemu-system-x86_64 >/dev/null 2>&1; then
  printf '  %-22s OK\n' qemu-system-x86_64
else
  warn "qemu-system-x86_64 assente: i test in QEMU non saranno possibili"
fi

# ---------------------------------------------------------------- 3. toolchain locale
log "recupero toolchain in $PREFIX (estrazione di pacchetti Debian, senza root)"
export PATH="$PREFIX/usr/bin:$PREFIX/usr/sbin:$PATH:/usr/sbin:/sbin"
DEBS=(mmdebstrap mtools xorriso libisoburn1t64 libisofs6t64 libburn4t64 libjte2)
for pkg in "${DEBS[@]}"; do
  if command -v "${pkg%%[0-9]*}" >/dev/null 2>&1 || [ -x "$PREFIX/usr/bin/$pkg" ]; then
    log "  $pkg gia' disponibile"
    continue
  fi
  log "  scarico $pkg"
  ( cd "$CACHE" && apt-get download "$pkg" >/dev/null 2>&1 ) || warn "download di $pkg fallito"
done
for deb in "$CACHE"/*.deb; do
  [ -f "$deb" ] || continue
  dpkg-deb -x "$deb" "$PREFIX" 2>/dev/null || true
done
log "verifica toolchain (config/build.conf: TOOLCHAIN_TOOLS)"
deps_check "$TOOLCHAIN_TOOLS" "toolchain" || die "toolchain incompleta dopo l'estrazione"
# xorriso e' dinamico: se mancano le librerie il binario esiste ma non parte.
if [ -x "$PREFIX/usr/bin/xorriso" ] && ! "$PREFIX/usr/bin/xorriso" --version >/dev/null 2>&1; then
  if LD_LIBRARY_PATH="$PREFIX/usr/lib/x86_64-linux-gnu:$PREFIX/lib/x86_64-linux-gnu" \
       "$PREFIX/usr/bin/xorriso" --version >/dev/null 2>&1; then
    log "  xorriso richiede LD_LIBRARY_PATH (vedi mk-iso.sh)"
  else
    warn "xorriso non funzionante: la ISO non sara' costruibile"
  fi
fi
mmdebstrap --version 2>/dev/null | head -1 | sed 's/^/  /'

# ---------------------------------------------------------------- 4. virtualizzazione
log "virtualizzazione"
if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then
  log "  /dev/kvm accessibile: i test useranno l'accelerazione KVM"
else
  warn "  /dev/kvm non accessibile: i test QEMU useranno TCG (piu' lenti)"
fi
command -v qemu-system-x86_64 >/dev/null && qemu-system-x86_64 --version | head -1 | sed 's/^/  /'
if [ -f /usr/share/ovmf/OVMF.fd ]; then
  log "  firmware UEFI per i test: /usr/share/ovmf/OVMF.fd"
elif [ -f /usr/share/OVMF/OVMF_CODE_4M.fd ]; then
  log "  firmware UEFI per i test: /usr/share/OVMF/OVMF_CODE_4M.fd"
else
  warn "  firmware OVMF non trovato: i test UEFI non saranno possibili"
fi

# ---------------------------------------------------------------- 5. struttura
log "struttura di progetto"
for d in build/rootfs build/initramfs build/squashfs build/iso \
         config/grub config/system config/system/lib config/initramfs config/xfce \
         scripts output logs tools/cache tools/root; do
  # build/rootfs e' un collegamento verso BUILD_ROOT creato da build.sh: con
  # l'area di lavoro assente il collegamento e' pendente e mkdir -p fallisce.
  # Il collegamento lo ricrea build.sh; qui si salta, senza fermare la fase.
  if [ -L "$PROJECT_DIR/$d" ]; then continue; fi
  mkdir -p "$PROJECT_DIR/$d"
done
log "  directory verificate"

# ---------------------------------------------------------------- 6. riepilogo
log "riepilogo"
cat <<EOF
  suite di build : trixie (Debian 13 stable)
  rootfs        : $PROJECT_DIR/build/rootfs
  immagine      : $(nightos_artifact_path image)
  ISO           : $(nightos_artifact_path iso)
  log           : $LOGFILE
EOF
log "ambiente pronto"
