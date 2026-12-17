#!/usr/bin/env bash
# NightOS - immagine ISO ibrida (BIOS + UEFI); versione e nomi da
# config/build.conf.
# Riusa gli stessi artefatti dell'immagine USB: kernel, initramfs, squashfs.
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_DIR"
# configurazione centrale: percorso di lavoro, nomi e identita' dell'artefatto
. "$PROJECT_DIR/scripts/lib/config.sh"
nightos_config_load || { printf 'iso: configurazione centrale non valida\n' >&2; exit 1; }
ROOTFS="$BUILD_ROOT/rootfs"
BUILD="$NIGHTOS_BUILD"
OUTDIR="$NIGHTOS_DIST"
TREE="$BUILD_ROOT/out/iso-tree"
ISO="$OUTDIR/$ARTIFACT_ISO_NAME"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1796428800}"
FAT_SERIAL_EFI="${FAT_SERIAL_EFI:-4e4f5333}"
ISO_DATE=$(date -u -d "@$SOURCE_DATE_EPOCH" +%Y%m%d%H%M%S)00
# PATH e LD_LIBRARY_PATH (librerie di xorriso) sono impostati da lib/config.sh

log() { printf '\033[1;36m[iso]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[iso] ERRORE:\033[0m %s\n' "$*" >&2; exit 1; }

KVER=$(cat "$BUILD/initramfs/kernel-version" 2>/dev/null) || die "kernel-version assente: eseguire prima la build"
KERNEL="$ROOTFS/boot/vmlinuz-$KVER"
INITRD="$BUILD/initramfs/initrd.img"
SQUASH="$BUILD/squashfs/nightos.squashfs"
for f in "$KERNEL" "$INITRD" "$SQUASH"; do
  [ -f "$f" ] || die "artefatto mancante: $f"
done

command -v grub-mkrescue >/dev/null || die "grub-mkrescue non disponibile"
command -v grub-mkstandalone >/dev/null || die "grub-mkstandalone non disponibile"
command -v xorriso >/dev/null || die "xorriso non disponibile"
command -v mformat >/dev/null || die "mformat non disponibile (mtools)"

# ISO9660 (livello 1/2) limita i file a 4 GiB: oltre, la ISO sarebbe creata
# ma il squashfs non sarebbe leggibile per intero. Meglio fermarsi prima.
SQL_BYTES=$(stat -c %s "$SQUASH")
if [ "$SQL_BYTES" -ge $(( 4 * 1024 * 1024 * 1024 - 1024 )) ]; then
  die "squashfs da $((SQL_BYTES / 1024 / 1024)) MiB: supera il limite di 4 GiB per file dell'ISO"
fi

log "preparazione albero ISO"
rm -rf "$TREE"
mkdir -p "$TREE/boot/grub" "$TREE/system" "$TREE/.disk"
cp "$KERNEL" "$TREE/boot/vmlinuz"
cp "$INITRD" "$TREE/boot/initrd.img"
cp "$SQUASH" "$TREE/system/nightos.squashfs"
( cd "$TREE/system" && sha256sum nightos.squashfs > nightos.squashfs.sha256 )
cp config/grub/grub-iso.cfg "$TREE/boot/grub/grub.cfg"
cp config/grub/recovery.cfg "$TREE/boot/grub/recovery.cfg"
# font del menu grafico UEFI: senza, gfxterm non disegna nulla (schermo nero)
mkdir -p "$TREE/boot/grub/fonts"
[ -f /usr/share/grub/unicode.pf2 ] && cp /usr/share/grub/unicode.pf2 "$TREE/boot/grub/fonts/unicode.pf2"
printf '%s %s - Debian %s - kernel %s - %s\n' "$NIGHTOS_NAME" "$NIGHTOS_VERSION" "$SUITE" "$KVER" "$NIGHTOS_SOURCE_DATE" > "$TREE/.disk/info"
chmod -R a+rX "$TREE"

log "generazione delle immagini di boot (grub-mkrescue, ISO temporanea)"
# grub-mkrescue aggiunge sempre GPT e APM (opzione -isohybrid-gpt-basdat): il
# firmware elenca le voci GPT, compreso il marcatore HFSPLUS che non e'
# avviabile. La ISO temporanea serve solo a ottenere eltorito.img ed efi.img;
# l'immagine finale viene costruita senza GPT/APM, con MBR ibrido + El Torito.
TMPISO="$BUILD_ROOT/out/nightos-grub.iso"
cleanup_tmpiso() { [ -n "${TMPISO:-}" ] && rm -f "$TMPISO"; }
trap cleanup_tmpiso EXIT
rm -f "$TMPISO" "$ISO"
grub-mkrescue -o "$TMPISO" "$TREE" -- \
  -volid "$ARTIFACT_ISO_VOLID" \
  -application_id "$NIGHTOS_NAME $NIGHTOS_VERSION" \
  -publisher "$NIGHTOS_NAME" 2>&1 | sed 's/^/  /'
[ -f "$TMPISO" ] || die "ISO temporanea non creata"

log "estrazione dell'immagine El Torito BIOS"
mkdir -p "$TREE/boot/grub/i386-pc"
xorriso -osirrox on -indev "$TMPISO" \
  -extract /boot/grub/i386-pc/eltorito.img "$TREE/boot/grub/i386-pc/eltorito.img" >/dev/null
[ -s "$TREE/boot/grub/i386-pc/eltorito.img" ] || die "eltorito.img mancante"
# eltorito.img e' solo il core: senza i moduli accanto, GRUB parte in rescue
# (normal.mod, part_*.mod, search.mod, linux.mod assenti). grub-mkrescue li
# mette normalmente nell'albero, ma qui l'albero viene ricostruito a mano:
# vanno copiati esplicitamente. eltorito.img/efi.img restano quelli estratti.
log "moduli GRUB per il boot BIOS"
find /usr/lib/grub/i386-pc -maxdepth 1 -type f \
  ! -name 'eltorito.img' ! -name 'efi.img' \
  -exec cp -a {} "$TREE/boot/grub/i386-pc/" \;
for m in normal.mod search.mod linux.mod part_msdos.mod iso9660.mod fat.mod; do
  [ -s "$TREE/boot/grub/i386-pc/$m" ] || die "modulo GRUB assente: $m"
done
chmod -R a+rX "$TREE/boot/grub/i386-pc"
rm -f "$TMPISO"
TMPISO=""
trap - EXIT

log "immagine EFI standalone (stesso schema dell'immagine USB)"
EFI_STAGE="$BUILD_ROOT/out/efi-stage"
rm -rf "$EFI_STAGE"
mkdir -p "$EFI_STAGE/EFI/BOOT"
grub-mkstandalone --format=x86_64-efi \
  --modules="part_gpt part_msdos fat ext2 normal linux echo search search_label configfile loadenv minicmd gzio all_video gfxterm font serial test true sleep reboot halt" \
  --locales="" --themes="" --fonts="" \
  --output="$EFI_STAGE/EFI/BOOT/BOOTX64.EFI" \
  "boot/grub/grub.cfg=$PROJECT_DIR/config/grub/embedded.cfg" \
  || die "grub-mkstandalone UEFI fallito"
[ -s "$EFI_STAGE/EFI/BOOT/BOOTX64.EFI" ] || die "BOOTX64.EFI non generato"
rm -f "$TREE/efi.img"
truncate -s $(( 16 * 1024 * 1024 )) "$TREE/efi.img"
mformat -i "$TREE/efi.img" -N "$FAT_SERIAL_EFI" -v NIGHTOS-EFI >/dev/null
mmd -i "$TREE/efi.img" ::/EFI ::/EFI/BOOT
find "$EFI_STAGE" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} + 2>/dev/null || true
mcopy -o -p -i "$TREE/efi.img" "$EFI_STAGE/EFI/BOOT/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI \
  || die "copia di BOOTX64.EFI in efi.img fallita"
[ -s "$TREE/efi.img" ] || die "efi.img non creata"
# Copia anche nell'albero ISO: alcuni strumenti Windows preparano la chiavetta
# cercando /EFI/BOOT nel filesystem ISO, non solo nell'immagine El Torito.
mkdir -p "$TREE/EFI/BOOT"
cp "$EFI_STAGE/EFI/BOOT/BOOTX64.EFI" "$TREE/EFI/BOOT/BOOTX64.EFI"

log "ISO finale: MBR ibrido + El Torito, senza GPT/APM"
MBR_IMG=/usr/lib/grub/i386-pc/boot_hybrid.img
[ -f "$MBR_IMG" ] || die "boot_hybrid.img assente ($MBR_IMG): serve grub-pc-bin"
# --grub2-mbr e' il patcher corretto per boot_hybrid.img: scrive in 0x1b0 il
# LBA (in settori da 512) del core BIOS, cioe' immagine El Torito + 4 settori.
# -isohybrid-mbr e' il patcher SYSLINUX e faceva partire il BIOS da USB/disk
# dal primo settore di eltorito.img (stub CD): il boot si fermava a "GRUB _".
xorriso -as mkisofs -o "$ISO" \
  --modification-date="$ISO_DATE" \
  --set_all_file_dates "$ISO_DATE" \
  -volid "$ARTIFACT_ISO_VOLID" \
  -appid "$NIGHTOS_NAME $NIGHTOS_VERSION" \
  -publisher "$NIGHTOS_NAME" \
  -b boot/grub/i386-pc/eltorito.img -no-emul-boot -boot-load-size 4 \
  -boot-info-table --grub2-boot-info \
  -eltorito-alt-boot -e efi.img -no-emul-boot \
  --grub2-mbr "$MBR_IMG" \
  -R -J -joliet-long -cache-inodes "$TREE" 2>&1 | sed 's/^/  /'

[ -f "$ISO" ] || die "ISO non creata"

# --grub2-mbr lascia vuota la tabella MBR: aggiunge la sola voce ISO9660 che
# rappresenta il supporto (tipo 0x17, inizio 0, attiva), come -isohybrid-mbr.
# Senza questa voce il firmware UEFI/USB non trova la partizione del supporto
# e usb_create_persist non potrebbe aggiungere NIGHTOS-PERSIST.
python3 - "$ISO" <<'PY' || die "patch della voce MBR ISO9660 non riuscita"
import os, struct, sys
path = sys.argv[1]
size = os.path.getsize(path)
if size % 512 or size == 0 or size // 512 > 0xffffffff:
    sys.exit('dimensione ISO non valida per la MBR')
sectors = size // 512
with open(path, 'r+b') as f:
    mbr = bytearray(f.read(512))
    if bytes(mbr[510:512]) != b'\x55\xaa':
        sys.exit('firma MBR assente')
    lba = sectors - 1
    cyl, head, sec = lba // (64 * 32), (lba // 32) % 64, lba % 32 + 1
    if cyl > 1023:
        cyl, head, sec = 1023, 254, 63
    mbr[446:510] = bytes(64)
    mbr[446:462] = bytes((0x80, 0, 1, 0, 0x17,
                           head, sec | ((cyl >> 8) & 3), cyl & 0xff)) + \
                    struct.pack('<II', 0, sectors)
    f.seek(0)
    f.write(mbr)
PY

# Controllo bloccante della struttura: niente GPT/APM, MBR + entrambi i boot.
AREA=$(xorriso -indev "$ISO" -report_system_area plain 2>/dev/null)
if printf '%s\n' "$AREA" | grep -qiE '(^|[[:space:]])(GPT|APM)([[:space:]]|$)'; then
  die "la ISO contiene ancora GPT/APM"
fi
printf '%s\n' "$AREA" | grep -q 'System area summary: MBR' \
  || die "la ISO non ha un MBR ibrido"
printf '%s\n' "$AREA" | grep -qE 'MBR partition[[:space:]]*:[[:space:]]*1[[:space:]]+0x80[[:space:]]+0x17[[:space:]]+0[[:space:]]+[0-9]+' \
  || die "la ISO non ha la partizione MBR ISO9660 attiva"
ET=$(xorriso -indev "$ISO" -report_el_torito plain 2>/dev/null)
printf '%s\n' "$ET" | grep -q 'BIOS' || die "El Torito BIOS assente"
printf '%s\n' "$ET" | grep -q 'UEFI' || die "El Torito UEFI assente"
SIZE=$(stat -c %s "$ISO")
log "ISO creata: $ISO ($((SIZE / 1024 / 1024)) MiB)"
( cd "$OUTDIR" && sha256sum "$ARTIFACT_ISO_NAME" > "$ARTIFACT_ISO_NAME.sha256" )
log "checksum: $(cut -d' ' -f1 "$ISO.sha256")"
log "verifica rapida del contenuto"
xorriso -indev "$ISO" -find / -type f -exec lsdl 2>/dev/null | grep -E 'vmlinuz|initrd|squashfs|grub.cfg' | sed 's/^/  /' || true
