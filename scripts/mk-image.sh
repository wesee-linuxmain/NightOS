#!/usr/bin/env bash
# NightOS - costruzione dell'immagine disco avviabile (USB)
# Layout MBR a TRE partizioni: due slot di sistema indipendenti (A/B) e la
# persistenza in mezzo, cosi' ogni MiB risparmiato va ai dati.
#   p1  FAT32  NIGHTOS-SYS      -> /boot (kernel, initramfs, GRUB) + slot A (system/nightos.squashfs)
#   p2  ext4   NIGHTOS-PERSIST  -> overlay/ + home/ (dati utente)
#   p3  FAT32  NIGHTOS-B    -> slot B (system/nightos.squashfs), vuoto alla consegna
# L'ordine p1/p2/p3 permette la migrazione di un supporto 1.0 senza toccare p1:
# si riduce p2 dalla fine e si crea p3 nello spazio liberato.
# Le due partizioni di sistema sono dimensionate sull'immagine reale.
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
# configurazione centrale: nomi, capienza e percorsi degli artefatti
. "$PROJECT_DIR/scripts/lib/config.sh"
nightos_config_load || { printf 'image: configurazione centrale non valida\n' >&2; exit 1; }
ROOTFS="$NIGHTOS_BUILD/rootfs"
BUILD="$NIGHTOS_BUILD"
OUTDIR="$NIGHTOS_DIST"
LOGFILE="$NIGHTOS_LOGS/image-build.log"
IMG="${IMG:-$OUTDIR/$ARTIFACT_IMAGE_NAME}"
# riserva per /boot: kernel attuale + precedente, initramfs, moduli GRUB BIOS,
# BOOTX64.EFI, font, BUILD-INFO e checksum. Misurata ~70 MiB, arrotondata.
BOOT_RESERVE_MB="${BOOT_RESERVE_MB:-160}"
export PATH="$PROJECT_DIR/tools/root/usr/bin:$PATH:/usr/sbin:/sbin"

log() { printf '\033[1;36m[image]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[image] ERRORE:\033[0m %s\n' "$*" >&2; exit 1; }

mkdir -p "$OUTDIR" "$(dirname "$LOGFILE")"
exec > >(tee -a "$LOGFILE") 2>&1

KVER=$(cat "$BUILD/initramfs/kernel-version")
SQUASH="$BUILD/squashfs/nightos.squashfs"
INITRD="$BUILD/initramfs/initrd.img"
KERNEL="$ROOTFS/boot/vmlinuz-$KVER"
[ -f "$SQUASH" ] || die "squashfs mancante ($SQUASH)"
[ -f "$INITRD" ] || die "initramfs mancante ($INITRD)"
[ -f "$KERNEL" ] || die "kernel mancante ($KERNEL)"

SQL_MB=$(( $(stat -c %s "$SQUASH") / 1024 / 1024 ))
SYS_MB=$(( SQL_MB + BOOT_RESERVE_MB ))
# FAT32 usa indirizzi a 32 bit: un singolo file non puo' superare 4 GiB - 1.
# Il controllo interrompe la build invece di produrre un'immagine che mcopy
# non riuscirebbe a scrivere per intero.
if [ "$SQL_MB" -ge 4095 ]; then
  die "squashfs da ${SQL_MB} MiB: supera il limite di 4 GiB per file su FAT32"
fi
if [ "$SYS_MB" -ge 4000 ]; then
  die "partizione di sistema da ${SYS_MB} MiB: troppo grande per FAT32 con margine"
fi
# Slot B: stessa immagine + margine per la crescita tra una release e l'altra.
SYSB_MB="${SYSB_MB:-$(( SQL_MB + 96 ))}"
[ "$SYSB_MB" -ge "$(( SQL_MB + 32 ))" ] || die "slot B da ${SYSB_MB} MiB: troppo piccolo per l'immagine ${SQL_MB} MiB"
[ "$SYSB_MB" -lt 4000 ] || die "slot B da ${SYSB_MB} MiB: troppo grande per FAT32 con margine"
PERSIST_MB=$(( TOTAL_MB - SYS_MB - SYSB_MB - 2 ))
[ "$PERSIST_MB" -gt 512 ] || die "immagine troppo piccola: persistenza ${PERSIST_MB} MiB"
OFF1=$(( 1 * 1024 * 1024 ))
OFF2=$(( OFF1 + SYS_MB * 1024 * 1024 ))
OFF3=$(( OFF2 + PERSIST_MB * 1024 * 1024 ))
log "layout: total=${TOTAL_MB}MiB slotA=${SYS_MB}MiB (squashfs ${SQL_MB} + riserva ${BOOT_RESERVE_MB}) persist=${PERSIST_MB}MiB slotB=${SYSB_MB}MiB"
log "offset: p1=$OFF1 p2=$OFF2 p3=$OFF3"
log "spazio per i dati: $(( PERSIST_MB * 100 / TOTAL_MB ))% della capacita'"

log "creazione immagine $IMG"
rm -f "$IMG"
truncate -s $(( TOTAL_MB * 1024 * 1024 )) "$IMG"

log "tabella partizioni (MBR)"
parted -s "$IMG" mklabel msdos
parted -s "$IMG" unit MiB mkpart primary fat32 1 $(( 1 + SYS_MB ))
parted -s "$IMG" set 1 esp on
parted -s "$IMG" set 1 boot on
parted -s "$IMG" unit MiB mkpart primary ext4 $(( 1 + SYS_MB )) $(( 1 + SYS_MB + PERSIST_MB ))
parted -s "$IMG" unit MiB mkpart primary fat32 $(( 1 + SYS_MB + PERSIST_MB )) 100%
parted -s "$IMG" unit MiB print

log "filesystem FAT32 sulla partizione di avvio+sistema"
# -T limita il filesystem alla dimensione della partizione: senza, mformat
# formatterebbe tutto il file dal punto di offset in poi (partizioni sovrapposte!)
mformat -i "$IMG@@$OFF1" -F -T $(( SYS_MB * 2048 )) -v NIGHTOS-SYS -H 32 -s 32

log "filesystem ext4 sulla partizione persistente"
mke2fs -q -t ext4 -F -b 4096 -L NIGHTOS-PERSIST -m 1 -E offset=$OFF2 "$IMG" \
  $(( PERSIST_MB * 1024 / 4 )) >/dev/null

# dimensione reale della partizione 3 (parted arrotonda al MiB)
P3_MB=$(( TOTAL_MB - 1 - SYS_MB - PERSIST_MB ))
[ "$P3_MB" -ge "$(( SQL_MB + 32 ))" ] || die "slot B effettivo ${P3_MB} MiB: insufficiente per ${SQL_MB} MiB"
log "filesystem FAT32 dello slot B (vuoto, pronto per l'aggiornamento)"
mformat -i "$IMG@@$OFF3" -F -T $(( P3_MB * 2048 )) -v NIGHTOS-B -H 32 -s 32

log "preparazione /boot (kernel, initramfs, GRUB)"
STAGE="$BUILD/esp-stage"
rm -rf "$STAGE"; mkdir -p "$STAGE/boot/grub" "$STAGE/EFI/BOOT" "$STAGE/boot/grub/fonts"
cp "$KERNEL" "$STAGE/boot/vmlinuz"
cp "$INITRD" "$STAGE/boot/initrd.img"
cp "$PROJECT_DIR/config/grub/grub.cfg" "$STAGE/boot/grub/grub.cfg"
# menu di recupero separato (richiamato dal prompt GRUB, non dal menu principale)
cp "$PROJECT_DIR/config/grub/recovery.cfg" "$STAGE/boot/grub/recovery.cfg"
echo "$KVER" > "$STAGE/boot/kernel-version"
# font per il menu grafico UEFI
if [ -f /usr/share/grub/unicode.pf2 ]; then
  cp /usr/share/grub/unicode.pf2 "$STAGE/boot/grub/fonts/unicode.pf2"
fi
log "GRUB UEFI standalone (BOOTX64.EFI)"
grub-mkstandalone --format=x86_64-efi \
  --modules="part_gpt part_msdos fat ext2 normal linux echo search search_label configfile loadenv minicmd gzio all_video gfxterm font test true sleep reboot halt" \
  --locales="" --themes="" --fonts="" \
  --output="$STAGE/EFI/BOOT/BOOTX64.EFI" \
  "boot/grub/grub.cfg=$PROJECT_DIR/config/grub/embedded.cfg" \
  || die "grub-mkstandalone UEFI fallito"
[ -f "$STAGE/EFI/BOOT/BOOTX64.EFI" ] || die "BOOTX64.EFI non generato"

log "GRUB BIOS: boot.img + core.img"
CORE="$BUILD/bios-core.img"
grub-mkimage -O i386-pc -o "$CORE" -p /boot/grub \
  -c "$PROJECT_DIR/config/grub/embedded.cfg" \
  -d /usr/lib/grub/i386-pc \
  biosdisk part_msdos fat ext2 normal linux echo search search_label configfile minicmd gzio test sleep reboot halt \
  || die "grub-mkimage BIOS fallito"
CORE_SIZE=$(stat -c %s "$CORE")
cp "$CORE" "$BUILD/core.img"
log "core.img: $CORE_SIZE byte (limite area di embedding: $(( 1024*1024 - 512 )) byte)"
[ "$CORE_SIZE" -lt $(( 1024*1024 - 512 )) ] || die "core.img troppo grande per l'area di embedding"

# moduli i386-pc sul supporto, cosi' il menu puo' caricare moduli aggiuntivi
mkdir -p "$STAGE/boot/grub/i386-pc"
cp /usr/lib/grub/i386-pc/*.mod /usr/lib/grub/i386-pc/*.lst "$STAGE/boot/grub/i386-pc/" 2>/dev/null || true

# mtools non crea le directory intermedie: prima mmd, poi i file.
copy_tree() {
  local stage="$1" off="$2"
  ( cd "$stage" && find . -mindepth 1 -type d -printf '%P\n' | sort ) | while read -r d; do
    [ -n "$d" ] && { mmd -i "$IMG@@$off" "::/$d" 2>/dev/null || true; }
  done
  ( cd "$stage" && find . -mindepth 1 -type f -printf '%P\n' | sort ) | while read -r f; do
    [ -n "$f" ] || continue
    mcopy -o -i "$IMG@@$off" "$stage/$f" "::/$f" || die "mcopy fallito su $f"
  done
}

log "popolamento della partizione di avvio+sistema"
SYSSTAGE="$BUILD/system-stage"
rm -rf "$SYSSTAGE"; mkdir -p "$SYSSTAGE/system"
cp "$SQUASH" "$SYSSTAGE/system/nightos.squashfs"
( cd "$SYSSTAGE/system" && sha256sum nightos.squashfs > nightos.squashfs.sha256 )
# Stato A/B: slot A attivo e confermato, slot B vuoto. Lo legge l'initramfs
# prima di montare il sistema (active/known_good/trials).
printf 'version=1\nactive=a\nknown_good=a\ntrials=0\n' > "$SYSSTAGE/system/slot-state"
{
  echo "NightOS - sistema Live"
  echo "build: $(date -Is)"
  echo "suite: trixie (Debian 13)"
  echo "kernel: $KVER"
  echo "squashfs: $(stat -c %s "$SQUASH") byte"
  echo "compressione: zstd"
} > "$SYSSTAGE/system/BUILD-INFO.txt"
copy_tree "$STAGE" "$OFF1"
copy_tree "$SYSSTAGE" "$OFF1"

log "scrittura del bootloader BIOS nel MBR"
BOOTIMG=/usr/lib/grub/i386-pc/boot.img
[ -f "$BOOTIMG" ] || die "boot.img non trovato"
# boot.img contiene 512 byte con un'area MBR placeholder: la tabella partizioni
# va salvata e ripristinata, altrimenti verrebbe cancellata.
PT_BACKUP="$BUILD/mbr-parttable.bin"
dd if="$IMG" bs=1 skip=446 count=64 of="$PT_BACKUP" status=none
dd if="$BOOTIMG" of="$IMG" bs=512 count=1 conv=notrunc status=none
dd if="$PT_BACKUP" of="$IMG" bs=1 seek=446 conv=notrunc status=none
printf '\x55\xaa' | dd of="$IMG" bs=1 seek=510 conv=notrunc status=none
dd if="$CORE" of="$IMG" bs=512 seek=1 conv=notrunc status=none
# core.img inizia al settore 1 (valore gia' presente in boot.img: 0x5c = 1)
printf '\x01\x00\x00\x00\x00\x00\x00\x00' | dd of="$IMG" bs=1 seek=92 conv=notrunc status=none
sync

log "verifica struttura"
parted -s "$IMG" unit MiB print
echo "--- settore di avvio (firma 55AA) ---"
od -A d -t x1 -j 510 -N 2 "$IMG"
echo "--- etichette partizioni ---"
blkid -p -O "$OFF1" "$IMG" || true
blkid -p -O "$OFF2" "$IMG" || true
blkid -p -O "$OFF3" "$IMG" || true

log "checksum immagine"
( cd "$OUTDIR" && sha256sum "$(basename "$IMG")" > "$(basename "$IMG").sha256" )
cat "$OUTDIR/$(basename "$IMG").sha256"
ls -lh "$IMG"
log "immagine creata"
