#!/usr/bin/env bash
# NightOS - costruzione dell'initramfs.
# Eseguito da build.sh tramite scripts/ns-exec.sh (uid 0 nella user namespace).
# Input:  $BUILD_ROOT/rootfs (moduli, busybox), $BUILD_ROOT/inputs/initramfs/init
# Output: $BUILD_ROOT/out/initramfs/initrd.img
set -Eeuo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1796428800}"

BUILD_ROOT="${BUILD_ROOT:-/var/tmp/nightos-build}"
ROOTFS="$BUILD_ROOT/rootfs"
INPUTS="$BUILD_ROOT/inputs"
OUT="$BUILD_ROOT/out/initramfs"
KVER="${KVER:-$(ls "$ROOTFS/lib/modules" | sort -V | tail -1)}"

log() { printf '\033[1;36m[initramfs]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[initramfs] ERRORE:\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "deve girare nella user namespace (uid 0)"
[ -d "$ROOTFS/lib/modules/$KVER" ] || die "moduli del kernel $KVER non trovati in $ROOTFS"
[ -f "$INPUTS/initramfs/init" ] || die "script init non trovato in $INPUTS/initramfs/init"
[ -f "$INPUTS/initramfs/shutdown" ] || die "script shutdown non trovato in $INPUTS/initramfs/shutdown"

log "kernel: $KVER"
mkdir -p "$BUILD_ROOT/out"
chmod 1777 "$BUILD_ROOT/out" 2>/dev/null || true
rm -rf "$OUT" 2>/dev/null || true
mkdir -p "$OUT/root"/{bin,sbin,etc,proc,sys,dev,run,tmp,newroot,lib/modules} || die "impossibile creare $OUT"
install -m 0755 "$INPUTS/initramfs/init" "$OUT/root/init"
install -m 0755 "$INPUTS/initramfs/shutdown" "$OUT/root/shutdown"
ln -sf /bin/busybox "$OUT/root/sbin/insmod"
ln -sf /bin/busybox "$OUT/root/sbin/mdev"
ln -sf /bin/busybox "$OUT/root/sbin/blkid"

# copia un binario del rootfs con le sue librerie condivise.
# Ritorna 1 se il binario non esiste: chi chiama usa il valore per decidere se
# creare collegamenti, e un ritorno 0 creava link pendenti nell'initramfs.
# implementazione unica (stessa sorgente del comando live): config/system/lib/
# viene copiata in inputs/config durante la build, quindi si accettano entrambi
# i percorsi (input di build e albero del progetto).
for _lib in "$(dirname "$0")/config/lib/nightos-initramfs.sh" \
            "$(dirname "$0")/../config/system/lib/nightos-initramfs.sh"; do
  [ -r "$_lib" ] && . "$_lib" && break
done
[ "$(type -t nightos_copy_with_libs)" = function ] || \
  die "libreria initramfs non trovata (nightos-initramfs.sh)"
copy_with_libs() {
  nightos_copy_with_libs "$ROOTFS$1" "$OUT/root" "$ROOTFS"
}

log "busybox statico"
BB=""
for cand in "$ROOTFS/bin/busybox" "$ROOTFS/usr/bin/busybox"; do
  [ -x "$cand" ] && BB="$cand" && break
done
[ -n "$BB" ] || die "busybox non trovato nel rootfs (pacchetto busybox-static)"
install -m 0755 "$BB" "$OUT/root/bin/busybox"
chroot "$OUT/root" /bin/busybox --install -s /bin 2>/dev/null || true
log "applet busybox: $(chroot "$OUT/root" /bin/busybox --list 2>/dev/null | wc -l)"

# I moduli Debian sono compressi .ko.xz: busybox insmod non li decomprime,
# quindi si usa kmod (che ha il decoder xz integrato).
log "kmod per i moduli compressi"
copy_with_libs /usr/bin/kmod
[ -x "$OUT/root/usr/bin/kmod" ] || die "kmod non copiato"
mv "$OUT/root/usr/bin/kmod" "$OUT/root/sbin/kmod"
rm -f "$OUT/root/sbin/insmod" "$OUT/root/sbin/modprobe"
ln -sf /sbin/kmod "$OUT/root/sbin/insmod"
ln -sf /sbin/kmod "$OUT/root/sbin/modprobe"
log "kmod installato come /sbin/insmod e /sbin/modprobe"

# blkid di busybox non supporta -L/-U (etichette): si usa quello di util-linux,
# necessario per trovare NIGHTOS-SYS e NIGHTOS-PERSIST per etichetta.
log "blkid di util-linux (ricerca per etichetta)"
copy_with_libs /usr/sbin/blkid
[ -x "$OUT/root/usr/sbin/blkid" ] || die "blkid di util-linux non copiato"
rm -f "$OUT/root/sbin/blkid"
mv "$OUT/root/usr/sbin/blkid" "$OUT/root/sbin/blkid"

log "calcolo dei moduli necessari (un modprobe per nome, ordine di dipendenza)"
# -S "$KVER": dentro il chroot modprobe userebbe il kernel dell'HOST (uname);
# il kernel del sistema Live e' un altro, quindi va indicato esplicitamente.
# L'elenco e' in un unico file, condiviso con nightos-mkinitramfs (runtime):
# cosi' le due liste non possono divergere.
MODS_LIST="$INPUTS/config/initramfs-modules.list"
[ -f "$MODS_LIST" ] || die "elenco dei moduli mancante: $MODS_LIST"
MODS=$(sed 's/#.*//' "$MODS_LIST")
log "moduli richiesti: $(printf '%s\n' $MODS | wc -l)"
: > "$OUT/modules.paths"
for m in $MODS; do
  # modprobe esce != 0 per i moduli non presenti (compilati builtin): non e' un errore
  chroot "$ROOTFS" /sbin/modprobe -S "$KVER" --show-depends "$m" 2>/dev/null \
    | awk '/^insmod/{print $2}' | sed 's#^/##' >> "$OUT/modules.paths" || true
done
awk '!seen[$0]++' "$OUT/modules.paths" > "$OUT/modules.paths.uniq"
mv "$OUT/modules.paths.uniq" "$OUT/modules.paths"
[ -s "$OUT/modules.paths" ] || die "nessun modulo individuato"
log "moduli individuati: $(wc -l < "$OUT/modules.paths")"

while read -r rel; do
  src="$ROOTFS/$rel"
  [ -f "$src" ] || continue
  mkdir -p "$OUT/root/$(dirname "$rel")"
  cp "$src" "$OUT/root/$rel"
  echo "/$rel" >> "$OUT/root/modules.list"
done < "$OUT/modules.paths"
log "moduli copiati: $(wc -l < "$OUT/root/modules.list")"

log "strumenti filesystem"
if ! chroot "$OUT/root" /bin/busybox --list 2>/dev/null | grep -qx 'fsck.ext4'; then
  copy_with_libs /usr/sbin/fsck.ext4
  copy_with_libs /usr/sbin/e2fsck
  log "inclusi fsck.ext4/e2fsck"
else
  log "busybox fornisce fsck.ext4"
fi
# usato al primo avvio dopo "nightos-storage --grow": allarga la persistenza
# alla dimensione della partizione estesa (circa 200 KiB nell'initramfs).
if copy_with_libs /usr/sbin/resize2fs; then
  ln -sf /usr/sbin/resize2fs "$OUT/root/sbin/resize2fs"
  log "incluso resize2fs"
else
  log "ATTENZIONE: resize2fs assente nel rootfs: l'espansione della persistenza non sara' possibile"
fi

# modules.dep rende possibile "modprobe <nome>" nell'initramfs (dipendenze e
# ordine di caricamento risolti dal kernel, non dallo script /init).
# modules.builtin permette di distinguere "integrato" da "mancante".
install -d -m 0755 "$OUT/root/lib/modules/$KVER"
for f in modules.dep modules.builtin modules.alias modules.alias.bin; do
  if [ -f "$ROOTFS/lib/modules/$KVER/$f" ]; then
    cp "$ROOTFS/lib/modules/$KVER/$f" "$OUT/root/lib/modules/$KVER/$f"
    log "incluso $f"
  fi
done

# Controllo esplicito dei moduli di input: senza questi la tastiera USB non
# funziona nella shell di recupero. Se il kernel li ha integrati va bene uguale.
for m in usbhid hid-generic; do
  if grep -q "$m\.ko" "$OUT/root/modules.list" 2>/dev/null; then
    log "modulo di input incluso: $m"
  elif grep -q "/$m\.ko" "$ROOTFS/lib/modules/$KVER/modules.builtin" 2>/dev/null; then
    log "modulo di input integrato nel kernel: $m"
  else
    log "ATTENZIONE: modulo di input $m non disponibile"
  fi
done

: > "$OUT/root/etc/mdev.conf"
ln -sf /proc/mounts "$OUT/root/etc/mtab"

log "normalizzazione timestamp initramfs"
# cpio conserva l'mtime dei file: senza questo passaggio l'initrd cambia a
# ogni build anche a contenuto identico. -h copre anche i collegamenti.
find "$OUT/root" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} + 2>/dev/null || true

log "creazione archivio cpio"
# sort -z rende deterministico l'ordine; gzip -n non scrive nome/data nel
# header. Insieme ai timestamp fissi, due build producono lo stesso initrd.
( cd "$OUT/root" && find . -print0 | LC_ALL=C sort -z | cpio --null --reproducible -o -H newc --quiet | gzip -9n ) > "$OUT/initrd.img"
SIZE=$(stat -c %s "$OUT/initrd.img")
log "initramfs creato: ${SIZE} byte ($((SIZE/1024/1024)) MiB)"
gzip -t "$OUT/initrd.img" && log "gzip OK"
ENTRIES=$(gzip -dc "$OUT/initrd.img" | cpio -t --quiet 2>/dev/null | wc -l)
log "elementi nell'archivio: $ENTRIES"
echo "$KVER" > "$OUT/kernel-version"
log "completato"
