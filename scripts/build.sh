#!/usr/bin/env bash
# NightOS - build riproducibile (base Debian 13 trixie); la versione viene
# da config/build.conf.
#   ./scripts/build.sh [prepare|rootfs|configure|initramfs|squashfs|image|iso|verify|all]
#
# Note tecniche:
#  * la build non richiede root: usa user namespace (mmdebstrap --mode=unshare)
#  * mmdebstrap scrive il rootfs con uid/gid del range subuid (100000+);
#    tutte le fasi successive girano con scripts/ns-exec.sh, che mappa quel
#    range su uid 0 preservando i gruppi speciali (shadow, messagebus, ...)
#  * input e output stanno in $BUILD_ROOT (/var/tmp/nightos-build) perche'
#    /home/<utente> e' 0700 e non e' attraversabile nella namespace
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
# Build come root reale (senza user namespace): i proprietari dei pacchetti
# possono essere applicati direttamente. La modalita' normale resta la user
# namespace con il range subuid.
export NIGHTOS_ROOT_BUILD="${NIGHTOS_ROOT_BUILD:-0}"
if [ "$NIGHTOS_ROOT_BUILD" = 1 ] && [ "$(id -u)" != 0 ]; then
  printf 'build: NIGHTOS_ROOT_BUILD=1 richiede root\n' >&2
  exit 1
fi
# configurazione centrale: suite, mirror, area di lavoro, nomi degli artefatti
. "$PROJECT_DIR/scripts/lib/config.sh"
nightos_config_load || { printf 'build: configurazione centrale non valida\n' >&2; exit 1; }
export SOURCE_DATE_EPOCH NIGHTOS_SOURCE_DATE LIBREWOLF_VERSION

ROOTFS="$BUILD_ROOT/rootfs"
INPUTS="$BUILD_ROOT/inputs"
OUT="$BUILD_ROOT/out"
NS="$PROJECT_DIR/scripts/ns-exec.sh"
LOGDIR="$NIGHTOS_LOGS"

mkdir -p "$LOGDIR" "$NIGHTOS_DIST" "$NIGHTOS_BUILD" "$BUILD_ROOT" "$OUT"
chmod 1777 "$OUT" 2>/dev/null || true

# rimuove un percorso creato da host o dalla namespace (proprieatari diversi)
wipe_path() {
  local p="$1"
  [ -e "$p" ] || [ -L "$p" ] || return 0
  rm -rf "$p" 2>/dev/null || "$NS" rm -rf "$p" 2>/dev/null || true
}
# la struttura richiesta dal progetto resta valida tramite link simbolici
link_dir() {
  local target="$1" link="$2"
  # un collegamento che punta a un percorso non piu' esistente (BUILD_ROOT
  # spostato) va rifatto, altrimenti le fasi successive non trovano l'albero
  if [ -L "$link" ] && [ -d "$link" ]; then return 0; fi
  if [ -L "$link" ]; then rm -f "$link"; fi
  if [ -d "$link" ]; then rmdir "$link" 2>/dev/null || true; fi
  [ -e "$link" ] || ln -sfn "$target" "$link"
}
link_dir "$ROOTFS"  "$NIGHTOS_BUILD/rootfs"
link_dir "$OUT/initramfs" "$NIGHTOS_BUILD/initramfs"
link_dir "$OUT/squashfs"  "$NIGHTOS_BUILD/squashfs"

log()  { printf '\033[1;34m[build]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[build] ERRORE:\033[0m %s\n' "$*" >&2; exit 1; }
trap 'die "comando fallito alla riga $LINENO"' ERR

check_space() {
  local avail_gb need="${1:-$BUILD_MIN_FREE_GB}"
  avail_gb=$(df -BG --output=avail "$BUILD_ROOT" | tail -1 | tr -dc '0-9')
  log "spazio disponibile: ${avail_gb} GiB (richiesti ${need} GiB)"
  [ "$avail_gb" -ge "$need" ] || die "spazio insufficiente"
}

stage_inputs() {
  log "preparazione input accessibili alla user namespace"
  rm -rf "$INPUTS"
  mkdir -p "$INPUTS"
  cp -a "$PROJECT_DIR/config/system" "$INPUTS/config"
  # Il branding XFCE (pannello, wallpaper, icone, xfconf) sta in config/xfce:
  # senza questa copia configure-rootfs non lo trova e il desktop resta con i
  # valori predefiniti di XFCE, compreso il compositing attivo (costo CPU su
  # schede senza accelerazione) e il pannello senza launcher del progetto.
  cp -a "$PROJECT_DIR/config/xfce" "$INPUTS/config/xfce"
  # permessi speciali da ripristinare (setuid/setgid persi nell'estrazione)
  cp -a "$PROJECT_DIR/config/system-modes.list" "$INPUTS/config/system-modes.list"
  cp -a "$PROJECT_DIR/config/system-owners.list" "$INPUTS/config/system-owners.list"
  # servono a nightos-update --repair e alla ricostruzione dell'initramfs
  mkdir -p "$INPUTS/config/grub" "$INPUTS/config/initramfs"
  cp -a "$PROJECT_DIR/config/grub/grub.cfg" "$INPUTS/config/grub/grub.cfg"
  cp -a "$PROJECT_DIR/config/grub/recovery.cfg" "$INPUTS/config/grub/recovery.cfg"
  cp -a "$PROJECT_DIR/config/initramfs/init" "$INPUTS/config/initramfs/init"
  cp -a "$PROJECT_DIR/config/initramfs/shutdown" "$INPUTS/config/initramfs/shutdown"
  mkdir -p "$INPUTS/initramfs"
  cp -a "$PROJECT_DIR/config/initramfs/init" "$INPUTS/initramfs/init"
  cp -a "$PROJECT_DIR/config/initramfs/shutdown" "$INPUTS/initramfs/shutdown"
  cp -a "$PROJECT_DIR/scripts/configure-rootfs.sh" "$INPUTS/configure-rootfs.sh"
  cp -a "$PROJECT_DIR/scripts/apply-config.sh" "$INPUTS/apply-config.sh"
  cp -a "$PROJECT_DIR/scripts/mk-initramfs.sh" "$INPUTS/mk-initramfs.sh"
  chmod -R a+rX "$INPUTS"
  log "input pronti in $INPUTS"
}

phase_prepare() {
  log "FASE prepare"
  bash "$PROJECT_DIR/scripts/prepare.sh"
}

phase_rootfs() {
  log "FASE rootfs: mmdebstrap $SUITE"
  if [ "${1:-}" = "--force" ]; then bash "$PROJECT_DIR/scripts/clean-rootfs.sh"; fi
  if [ -d "$ROOTFS/etc" ]; then
    log "rootfs esistente, salto (usare 'rootfs --force' per ricrearlo)"
    return 0
  fi
  local pkgs comp_args=() c
  # i commenti possono stare anche a fine riga ("pacchetto # motivo")
  pkgs=$(sed 's/#.*//' "$PROJECT_DIR/config/system/packages.list" | grep -vE '^[[:space:]]*$' | tr -d ' ' | tr '\n' ',' | sed 's/,$//')
  IFS=',' read -r -a _comps <<< "$COMPONENTS"
  for c in "${_comps[@]}"; do comp_args+=("--components=$c"); done
  # root reale: modalita' root, i maintainer script girano nel chroot e i
  # proprietari dei pacchetti vengono applicati senza mappature subuid.
  # utente normale: user namespace con il range subuid (comportamento storico).
  local mode=unshare
  [ "$(id -u)" = 0 ] && mode=root
  mmdebstrap --mode="$mode" --variant=minbase --architectures=amd64 \
    "${comp_args[@]}" \
    --include="$pkgs" \
    --aptopt='APT::Install-Recommends "false";' \
    "$SUITE" "$ROOTFS" "$MIRROR" 2>&1 | tee "$LOGDIR/rootfs-build.log"
  [ -d "$ROOTFS/etc" ] || die "rootfs non creato"
  log "rootfs creato ($(grep -c '^Package:' "$ROOTFS/var/lib/dpkg/status") pacchetti)"
}

phase_configure() {
  log "FASE configure"
  [ -d "$ROOTFS/etc" ] || die "rootfs assente: eseguire prima 'rootfs'"
  bash "$PROJECT_DIR/scripts/fix-ownership.sh" || die "proprietari del rootfs non normalizzabili"
  stage_inputs
  BUILD_ROOT="$BUILD_ROOT" NIGHTOS_VERSION="$NIGHTOS_VERSION" \
    NIGHTOS_SOURCE_DATE="$NIGHTOS_SOURCE_DATE" SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH" \
    LIBREWOLF_VERSION="$LIBREWOLF_VERSION" \
    "$NS" bash "$INPUTS/apply-config.sh" 2>&1 | tee "$LOGDIR/configure.log"
  log "configurazione completata"
}

phase_initramfs() {
  log "FASE initramfs"
  [ -d "$ROOTFS/lib/modules" ] || die "rootfs assente"
  stage_inputs
  wipe_path "$OUT/initramfs"
  BUILD_ROOT="$BUILD_ROOT" "$NS" bash "$INPUTS/mk-initramfs.sh" 2>&1 | tee "$LOGDIR/initramfs.log"
  [ -f "$OUT/initramfs/initrd.img" ] || die "initramfs non creato"
  log "initramfs: $(du -h "$OUT/initramfs/initrd.img" | cut -f1)"
}

phase_squashfs() {
  log "FASE squashfs"
  [ -d "$ROOTFS/etc" ] || die "rootfs assente"
  local out="$OUT/squashfs/nightos.squashfs"
  local flat=0 owners="$BUILD_ROOT/rootfs-owners.tsv"
  [ "$(stat -c %u "$ROOTFS" 2>/dev/null)" = "$(id -u)" ] && flat=1
  # Rootfs piatto: se la mappa non c'e' ancora, si ricava dallo squashfs
  # precedente (stessi percorsi, stessi proprietari dei pacchetti) prima di
  # sovrascriverlo.
  if [ "$flat" = 1 ] && [ ! -s "$owners" ] && [ -f "$out" ]; then
    bash "$PROJECT_DIR/scripts/save-rootfs-owners.sh" "$out" "$owners" || true
  fi
  wipe_path "$OUT/squashfs"
  "$NS" mkdir -p "$OUT/squashfs"
  # -no-exports: nessun NFS in NightOS, la tabella di export non serve e il
  # kernel non deve costruirla nel path di lookup (metadati piu' piccoli).
  # -repro-time fissa anche i timestamp degli inode; SOURCE_DATE_EPOCH viene
  # rimosso per questa invocazione perche' mksquashfs rifiuta entrambi.
  #
  # Rootfs piatto (estratto dallo squashfs precedente o build root reale): i
  # file appartengono tutti all'utente, quindi i proprietari originali dei
  # pacchetti vengono applicati con le pseudo-definizioni.
  if [ "$flat" = 1 ] && [ -s "$owners" ]; then
    log "rootfs piatto: proprietari originali applicati con pseudo-definizioni"
    python3 - "$ROOTFS" "$owners" "$OUT/squashfs/pseudo.txt" <<'PY'
import fnmatch, os, subprocess, sys
root, owners_path, out_path = sys.argv[1:4]
owners = {}
# Stessi percorsi esclusi da mksquashfs: una pseudo-definizione "m" su un
# path escluso fa fallire la creazione dell'immagine.
excluded_dirs = {"proc", "sys", "dev", "run", "tmp", "var/tmp",
                 "var/cache/apt", "var/lib/apt/lists", "var/log/journal"}

with open(owners_path, encoding="utf-8", errors="surrogateescape") as fh:
    for line in fh:
        p, u, g = line.rstrip("\n").split("\t")
        owners[p] = (int(u), int(g))

def quote(path):
    if any(c.isspace() for c in path) or '"' in path or "\\" in path:
        return '"' + path.replace("\\", "\\\\").replace('"', '\\"') + '"'
    return path

listing = subprocess.check_output(
    ["find", root, "-mindepth", "1", "-printf", "%P\t%y\t%m\n"]
)
with open(out_path, "w", encoding="utf-8", errors="surrogateescape") as out:
    for raw in listing.splitlines():
        path, kind, mode = raw.decode("utf-8", "surrogateescape").split("\t")
        if any(path == d or path.startswith(d + "/") for d in excluded_dirs):
            continue
        if fnmatch.fnmatch(path, "boot/initrd.img-*"):
            continue
        uid, gid = owners.get(path, (0, 0))
        if uid > 65535 or gid > 65535:
            uid = gid = 0
        # "m" modifica i metadati di un elemento gia' presente: i dati del
        # file restano quelli dell'albero, cambiano solo mode/uid/gid.
        out.write("%s m %s %d %d\n" % (quote(path), mode, uid, gid))
PY
    env -u SOURCE_DATE_EPOCH mksquashfs "$ROOTFS" "$out" \
      -comp zstd -Xcompression-level 19 -b 1M -noappend -no-exports \
      -repro-time "$SOURCE_DATE_EPOCH" -pf "$OUT/squashfs/pseudo.txt" \
      -force-uid 0 -force-gid 0 -pseudo-override \
      -wildcards -e proc sys dev run tmp var/tmp var/cache/apt var/lib/apt/lists var/log/journal 'boot/initrd.img-*' \
      2>&1 | tee "$LOGDIR/squashfs.log" | grep -E 'Filesystem size|Compression|Number of files|Number of inodes' || true
  else
    env -u SOURCE_DATE_EPOCH "$NS" mksquashfs "$ROOTFS" "$out" \
      -comp zstd -Xcompression-level 19 -b 1M -noappend -no-exports \
      -repro-time "$SOURCE_DATE_EPOCH" \
      -wildcards -e proc sys dev run tmp var/tmp var/cache/apt var/lib/apt/lists var/log/journal 'boot/initrd.img-*' \
      2>&1 | tee "$LOGDIR/squashfs.log" | grep -E 'Filesystem size|Compression|Number of files|Number of inodes' || true
  fi
  [ -f "$out" ] || die "squashfs non creato"
  log "squashfs: $(du -h "$out" | cut -f1)"
  "$NS" bash -c "cd '$OUT/squashfs' && sha256sum nightos.squashfs > nightos.squashfs.sha256"
}

phase_iso() {
  log "FASE iso"
  [ -f "$PROJECT_DIR/build/squashfs/nightos.squashfs" ] || die "squashfs assente: eseguire prima 'squashfs'"
  BUILD_ROOT="$BUILD_ROOT" bash "$PROJECT_DIR/scripts/mk-iso.sh" 2>&1 | tee "$LOGDIR/iso.log"
}

phase_image() {
  log "FASE image"
  BUILD_ROOT="$BUILD_ROOT" TOTAL_MB="$TOTAL_MB" bash "$PROJECT_DIR/scripts/mk-image.sh" 2>&1 | tee "$LOGDIR/image.log"
}

phase_verify() {
  log "FASE verify"
  BUILD_ROOT="$BUILD_ROOT" bash "$PROJECT_DIR/scripts/verify.sh"
}

phase_all() {
  check_space
  phase_prepare
  phase_rootfs
  phase_configure
  phase_initramfs
  phase_squashfs
  phase_image
  phase_iso
  phase_verify
}

USAGE="uso: $0 [prepare|rootfs [--force]|configure|initramfs|squashfs|image|iso|verify|all] [fase ...]"
[ $# -gt 0 ] || set -- all
while [ $# -gt 0 ]; do
  case "$1" in
    prepare)   phase_prepare;   shift ;;
    rootfs)    shift; phase_rootfs "${1:-}"; [ "${1:-}" = --force ] && shift ;;
    configure) phase_configure; shift ;;
    initramfs) phase_initramfs; shift ;;
    squashfs)  phase_squashfs;  shift ;;
    image)     phase_image;     shift ;;
    iso)       phase_iso;       shift ;;
    verify)    phase_verify;    shift ;;
    all)       phase_all;       shift ;;
    *) echo "$USAGE" >&2; exit 1 ;;
  esac
done
