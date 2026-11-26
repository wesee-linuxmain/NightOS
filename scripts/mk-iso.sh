#!/usr/bin/env bash
# NightOS 1.0 - immagine ISO ibrida (BIOS + UEFI)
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
command -v xorriso >/dev/null || die "xorriso non disponibile"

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
printf '%s %s - Debian %s - kernel %s\n' "$NIGHTOS_NAME" "$NIGHTOS_VERSION" "$SUITE" "$KVER" > "$TREE/.disk/info"
chmod -R a+rX "$TREE"

log "grub-mkrescue (BIOS El Torito + UEFI + ibrida)"
rm -f "$ISO"
grub-mkrescue -o "$ISO" "$TREE" -- \
  -volid "$ARTIFACT_ISO_VOLID" \
  -application_id "$NIGHTOS_NAME $NIGHTOS_VERSION" \
  -publisher "$NIGHTOS_NAME" 2>&1 | sed 's/^/  /'

[ -f "$ISO" ] || die "ISO non creata"
SIZE=$(stat -c %s "$ISO")
log "ISO creata: $ISO ($((SIZE / 1024 / 1024)) MiB)"
( cd "$OUTDIR" && sha256sum "$ARTIFACT_ISO_NAME" > "$ARTIFACT_ISO_NAME.sha256" )
log "checksum: $(cut -d' ' -f1 "$ISO.sha256")"
log "verifica rapida del contenuto"
xorriso -indev "$ISO" -find / -type f -exec lsdl 2>/dev/null | grep -E 'vmlinuz|initrd|squashfs|grub.cfg' | sed 's/^/  /' || true
