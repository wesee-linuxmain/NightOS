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
. "$PROJECT_DIR/scripts/lib/usb.sh"
ROOTFS="$NIGHTOS_BUILD/rootfs"
BUILD="$NIGHTOS_BUILD"
OUTDIR="$NIGHTOS_DIST"
LOGFILE="$NIGHTOS_LOGS/image-build.log"
# L'immagine costruita va in build/out, non in dist/: dist/ contiene gli
# artefatti rilasciati e deve cambiare solo con una release esplicita. verify.sh
# controlla per default questo file, cioe' quello appena costruito.
IMG="${IMG:-$BUILD/out/$ARTIFACT_IMAGE_NAME}"
mkdir -p "$BUILD/out"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1796428800}"
PERSIST_UUID="${PERSIST_FS_UUID:-11111111-2222-3333-4444-555555555555}"
FAT_SERIAL_A="${FAT_SERIAL_A:-4e4f5331}"
FAT_SERIAL_B="${FAT_SERIAL_B:-4e4f5332}"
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
# Oltre all'immagine uno slot contiene kernel e initramfs (anche quello
# precedente, per il rollback): 128 MiB coprono ~40 MiB di catena di avvio, il
# file .new durante la scrittura e la frammentazione di FAT32.
SYSB_MB="${SYSB_MB:-$(( SQL_MB + 128 ))}"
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
# Lo slot B resta FAT32 come filesystem, ma il tipo MBR e' 0x83 (Linux) e non
# 0x0c (FAT32 LBA): il firmware UEFI elenca come voci di avvio le partizioni
# FAT32 anche senza EFI/BOOT e mostrava "Partizione 3" oltre alla 1. Con 0x83
# la chiavetta compare una sola volta; GRUB e il kernel leggono il filesystem,
# non il tipo MBR. La partizione 1 resta ESP (0xef) con flag di avvio.
usb_set_part_type "$IMG" 3 83
parted -s "$IMG" unit MiB print

log "filesystem FAT32 sulla partizione di avvio+sistema"
# -T limita il filesystem alla dimensione della partizione: senza, mformat
# formatterebbe tutto il file dal punto di offset in poi (partizioni sovrapposte!)
mformat -i "$IMG@@$OFF1" -F -T $(( SYS_MB * 2048 )) -N "$FAT_SERIAL_A" -v NIGHTOS-SYS -H 32 -s 32

log "filesystem ext4 sulla partizione persistente"
mke2fs -q -t ext4 -F -b 4096 -L NIGHTOS-PERSIST -m 1 \
  -U "$PERSIST_UUID" -E offset=$OFF2,hash_seed="$PERSIST_UUID" "$IMG" \
  $(( PERSIST_MB * 1024 / 4 )) >/dev/null

# dimensione reale della partizione 3 (parted arrotonda al MiB)
P3_MB=$(( TOTAL_MB - 1 - SYS_MB - PERSIST_MB ))
[ "$P3_MB" -ge "$(( SQL_MB + 32 ))" ] || die "slot B effettivo ${P3_MB} MiB: insufficiente per ${SQL_MB} MiB"
log "filesystem FAT32 dello slot B (vuoto, pronto per l'aggiornamento)"
mformat -i "$IMG@@$OFF3" -F -T $(( P3_MB * 2048 )) -N "$FAT_SERIAL_B" -v NIGHTOS-B -H 32 -s 32

log "preparazione /boot (kernel, initramfs, GRUB)"
STAGE="$BUILD/esp-stage"
rm -rf "$STAGE"; mkdir -p "$STAGE/boot/grub" "$STAGE/EFI/BOOT" "$STAGE/boot/grub/fonts"
# La catena di avvio dello slot A sta in /boot/a, accanto alla sua immagine
# (system/nightos.squashfs): l'aggiornamento scrive kernel, initramfs e menu
# GRUB nello stesso slot, cosi' un rollback riporta indietro tutto.
# /boot/vmlinuz resta per i supporti e gli strumenti del layout precedente.
mkdir -p "$STAGE/boot/a"
cp "$KERNEL" "$STAGE/boot/a/vmlinuz"
cp "$INITRD" "$STAGE/boot/a/initrd.img"
echo "$KVER" > "$STAGE/boot/a/kernel-version"
# marcatore per GRUB: senza /boot/slot-b viene avviato lo slot A
: > "$STAGE/boot/slot-a"
# Copie "storiche" in /boot, accanto a quelle dello slot: servono al menu GRUB
# dei supporti 1.0-1.2 (che cerca /boot/vmlinuz), all'ISO e agli strumenti di
# diagnostica che leggono il kernel dal supporto, non dallo slot.
cp "$KERNEL" "$STAGE/boot/vmlinuz"
cp "$INITRD" "$STAGE/boot/initrd.img"
cp "$PROJECT_DIR/config/grub/grub.cfg" "$STAGE/boot/grub/grub.cfg"
# Blocco d'ambiente di GRUB: contatore dei tentativi e slot da avviare. Nasce
# coerente con lo stato iniziale (slot A, nessun tentativo in corso); l'updater
# e nightos-slot-health lo aggiornano con lo stesso formato di grub-editenv.
{
  printf '# GRUB Environment Block\n'
  printf '# WARNING: Do not edit this file by tools other than grub-editenv!!!\n'
  printf 'next=a\nfallback=a\ntries=0\nrecordfail=0\n'
} > "$STAGE/boot/grub/grubenv"
SIZE_ENV=$(stat -c %s "$STAGE/boot/grub/grubenv")
if [ "$SIZE_ENV" -lt 1024 ]; then
  dd if=/dev/zero bs=1 count=$((1024 - SIZE_ENV)) 2>/dev/null | tr '\0' '#' >> "$STAGE/boot/grub/grubenv"
fi
# menu di recupero separato (richiamato dal prompt GRUB, non dal menu principale)
cp "$PROJECT_DIR/config/grub/recovery.cfg" "$STAGE/boot/grub/recovery.cfg"
echo "$KVER" > "$STAGE/boot/kernel-version"
# font per il menu grafico UEFI
if [ -f /usr/share/grub/unicode.pf2 ]; then
  cp /usr/share/grub/unicode.pf2 "$STAGE/boot/grub/fonts/unicode.pf2"
fi
log "GRUB UEFI standalone (BOOTX64.EFI)"
grub-mkstandalone --format=x86_64-efi \
  --modules="part_gpt part_msdos fat ext2 normal linux echo search search_label configfile loadenv minicmd gzio all_video gfxterm font serial test true sleep reboot halt" \
  --locales="" --themes="" --fonts="" \
  --output="$STAGE/EFI/BOOT/BOOTX64.EFI" \
  "boot/grub/grub.cfg=$PROJECT_DIR/config/grub/embedded.cfg" \
  || die "grub-mkstandalone UEFI fallito"
[ -f "$STAGE/EFI/BOOT/BOOTX64.EFI" ] || die "BOOTX64.EFI non generato"

# Il config incorporato in core.img non passa dal parser dei file: GRUB lo
# esegue in modalita' sourcecode, dove '#' e 'if' non esistono ("Unknown
# command `if'"). Per questo core.img usa config/grub/core.cfg, lineare e senza
# commenti, mentre embedded.cfg (con commenti e condizionali) resta il menu
# incorporato del bootloader UEFI standalone, che invece lo legge come file.
log "GRUB BIOS: boot.img + core.img"
CORE="$BUILD/bios-core.img"
grub-mkimage -O i386-pc -o "$CORE" -p /boot/grub \
  -c "$PROJECT_DIR/config/grub/core.cfg" \
  -d /usr/lib/grub/i386-pc \
  biosdisk part_msdos fat ext2 normal linux echo search search_fs_file search_label configfile minicmd gzio serial test sleep reboot halt loadenv \
  || die "grub-mkimage BIOS fallito"
CORE_SIZE=$(stat -c %s "$CORE")
cp "$CORE" "$BUILD/core.img"
log "core.img: $CORE_SIZE byte (limite area di embedding: $(( 1024*1024 - 512 )) byte)"
[ "$CORE_SIZE" -lt $(( 1024*1024 - 512 )) ] || die "core.img troppo grande per l'area di embedding"

# Controlli sul bootstrap BIOS. Il config incorporato in core.img e' eseguito
# in modalita' sourcecode: commenti e 'if' non esistono, e una riga non valida
# interrompe lo script PRIMA di cercare la partizione. E' esattamente il guasto
# della release 1.2, che incorporava embedded.cfg: GRUB restava al prompt
# 'grub>' con prefix e root vuoti. Qui si fallisce in build, non sul campo.
CORE_CFG="$PROJECT_DIR/config/grub/core.cfg"
grep -q 'configfile' "$CORE_CFG" || die "core.cfg non carica il menu (configfile assente)"
if grep -nE '^[[:space:]]*(#|if([[:space:]]|$)|elif([[:space:]]|$)|else[[:space:]]*$|fi[[:space:]]*$|then[[:space:]]*$)' "$CORE_CFG"; then
  die "core.cfg contiene costrutti non validi in modalita' sourcecode (commenti/if)"
fi
# Canarino: lo stesso core senza -c deve essere piu' piccolo. Se non lo e', il
# config non e' stato incorporato e la catena BIOS e' muta.
grub-mkimage -O i386-pc -o "$BUILD/core-nocfg.img" -p /boot/grub \
  -d /usr/lib/grub/i386-pc \
  biosdisk part_msdos fat ext2 normal linux echo search search_fs_file search_label configfile minicmd gzio serial test sleep reboot halt loadenv \
  || die "grub-mkimage BIOS (canarino) fallito"
[ "$CORE_SIZE" -gt "$(stat -c %s "$BUILD/core-nocfg.img")" ] \
  || die "core.img non contiene la configurazione incorporata (bootstrap BIOS assente)"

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
    mcopy -o -p -i "$IMG@@$off" "$stage/$f" "::/$f" || die "mcopy fallito su $f"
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
  echo "build: $(date -u -d "@$SOURCE_DATE_EPOCH" -Is)"
  echo "suite: trixie (Debian 13)"
  echo "kernel: $KVER"
  echo "squashfs: $(stat -c %s "$SQUASH") byte"
  echo "compressione: zstd"
} > "$SYSSTAGE/system/BUILD-INFO.txt"
find "$STAGE" "$SYSSTAGE" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} + 2>/dev/null || true
copy_tree "$STAGE" "$OFF1"
copy_tree "$SYSSTAGE" "$OFF1"

log "scrittura del bootloader BIOS (MBR + area di embedding)"
# Unica implementazione della scrittura MBR/core: la stessa usata da
# repair-bios-boot.sh per riparare un'immagine gia' scritta. Preserva la
# tabella delle partizioni e azzera il resto dell'area di embedding.
bash "$PROJECT_DIR/scripts/write-bios-boot.sh" "$IMG" "$CORE" \
  || die "scrittura dell'area di avvio BIOS fallita"

log "verifica struttura"
parted -s "$IMG" unit MiB print
echo "--- settore di avvio (firma 55AA) ---"
od -A d -t x1 -j 510 -N 2 "$IMG"
echo "--- etichette partizioni ---"
blkid -p -O "$OFF1" "$IMG" || true
blkid -p -O "$OFF2" "$IMG" || true
blkid -p -O "$OFF3" "$IMG" || true

log "checksum immagine"
( cd "$(dirname "$IMG")" && sha256sum "$(basename "$IMG")" > "$(basename "$IMG").sha256" )
cat "$IMG.sha256"
ls -lh "$IMG"
log "immagine creata"
