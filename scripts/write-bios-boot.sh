#!/usr/bin/env bash
# NightOS - scrittura dell'area di avvio BIOS di un'immagine disco.
#
# Scrive boot.img nel settore 0 e core.img nei settori successivi, fino
# all'inizio della prima partizione, PRESERVANDO la tabella delle partizioni
# (byte 446-509) e la firma 55AA. E' l'unica implementazione di questa
# operazione: la usano mk-image.sh (immagini nuove) e repair-bios-boot.sh
# (riparazione di immagini 1.x con bootloader BIOS non funzionante).
#
# Uso: write-bios-boot.sh <immagine> <core.img>
set -Eeuo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$PROJECT_DIR/tools/root/usr/bin:$PATH:/usr/sbin:/sbin"
die() { printf 'write-bios-boot: ERRORE: %s\n' "$*" >&2; exit 1; }

IMG=${1:-}
CORE=${2:-}
[ -n "$IMG" ] && [ -f "$IMG" ] || die "immagine mancante ($IMG)"
[ -n "$CORE" ] && [ -f "$CORE" ] || die "core.img mancante ($CORE)"
BOOTIMG=/usr/lib/grub/i386-pc/boot.img
[ -f "$BOOTIMG" ] || die "boot.img di GRUB non trovato ($BOOTIMG)"

# Firma MBR presente: senza, non e' un disco partizionato e non si scrive.
sig=$(dd if="$IMG" bs=1 skip=510 count=2 status=none | od -An -tx1 | tr -d ' \n')
[ "$sig" = "55aa" ] || die "firma MBR 55AA assente: immagine non partizionata ($sig)"

# Inizio della prima partizione in byte: core.img deve restare nell'area di
# embedding fra il MBR e la partizione (nessun settore della partizione toccato).
P1_BYTES=$(parted -s -m "$IMG" unit B print 2>/dev/null \
    | awk -F: '$1 == 1 { gsub(/B$/, "", $2); print $2 }')
case "${P1_BYTES:-}" in ''|*[!0-9]*) die "inizio della prima partizione non leggibile" ;; esac
[ "$P1_BYTES" -gt 512 ] || die "area di embedding assente (prima partizione a $P1_BYTES byte)"

CORE_SIZE=$(stat -c %s "$CORE")
[ "$CORE_SIZE" -gt 0 ] || die "core.img vuoto"
[ $(( 512 + CORE_SIZE )) -le "$P1_BYTES" ] \
    || die "core.img ($CORE_SIZE byte) non entra nell'area di avvio ($((P1_BYTES - 512)) byte)"

PT_BACKUP=$(mktemp "${TMPDIR:-/tmp}/nightos-pt.XXXXXX") || die "mktemp fallito"
trap 'rm -f "$PT_BACKUP"' EXIT
dd if="$IMG" bs=1 skip=446 count=64 of="$PT_BACKUP" status=none

dd if="$BOOTIMG" of="$IMG" bs=512 count=1 conv=notrunc status=none
dd if="$PT_BACKUP" of="$IMG" bs=1 seek=446 conv=notrunc status=none
printf '\x55\xaa' | dd of="$IMG" bs=1 seek=510 conv=notrunc status=none
dd if="$CORE" of="$IMG" bs=512 seek=1 conv=notrunc status=none
# GRUB legge core.img a partire dal settore 1 (campo a offset 0x5c).
printf '\x01\x00\x00\x00\x00\x00\x00\x00' | dd of="$IMG" bs=1 seek=92 conv=notrunc status=none

# Azzera il resto dell'area di embedding: un core.img precedente piu' grande
# non deve restare li' (blocklist vecchie, dati stantii).
CORE_END=$(( (512 + CORE_SIZE + 511) / 512 * 512 ))
if [ "$CORE_END" -lt "$P1_BYTES" ]; then
    dd if=/dev/zero of="$IMG" bs=512 seek=$((CORE_END / 512)) \
        count=$(( (P1_BYTES - CORE_END) / 512 )) conv=notrunc status=none
fi
sync

# Controllo finale: la tabella delle partizioni e la firma non sono cambiate.
dd if="$IMG" bs=1 skip=446 count=64 status=none | cmp -s - "$PT_BACKUP" \
    || die "la tabella delle partizioni e' cambiata durante la scrittura"
sig=$(dd if="$IMG" bs=1 skip=510 count=2 status=none | od -An -tx1 | tr -d ' \n')
[ "$sig" = "55aa" ] || die "firma MBR persa durante la scrittura"
printf 'area di avvio BIOS scritta: boot.img + core.img (%s byte), partizioni intatte\n' "$CORE_SIZE"
