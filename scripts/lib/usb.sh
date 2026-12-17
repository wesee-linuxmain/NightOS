#!/usr/bin/env bash
# NightOS - funzioni di sicurezza e scrittura per i supporti USB.
# ---------------------------------------------------------------
# Solo dispositivi USB interi (mai partizioni, mai dischi interni). Le funzioni
# lavorano sia su un dispositivo a blocchi sia su un file immagine: parted,
# sfdisk, mke2fs e blkid accettano entrambi, cosi' la verifica statica esercita
# lo stesso codice della scrittura reale senza privilegi.
# ---------------------------------------------------------------

# usb_size_bytes DEV|FILE: dimensione in byte.
usb_size_bytes() {
  if [ -b "$1" ]; then
    blockdev --getsize64 "$1"
  else
    stat -c %s "$1"
  fi
}

# _usb_mbr_entries DEV|FILE: righe "<numero> <inizio> <dimensione>" in byte.
_usb_mbr_entries() {
  python3 - "$1" <<'PY'
import struct, sys
p = sys.argv[1]
with open(p, 'rb') as f:
    mbr = f.read(512)
if len(mbr) < 512 or mbr[510:512] != b'\x55\xaa':
    sys.exit(2)
for i in range(4):
    e = mbr[446 + i*16: 446 + (i+1)*16]
    ptype = e[4]
    start, size = struct.unpack('<II', e[8:16])
    if ptype and size:
        print(i+1, start*512, size*512)
PY
}

# _usb_mbr_set_entry DEV|FILE NUM [START_BYTES] [SIZE_BYTES] [TYPE]: riscrive
# una voce della tabella MBR; un argomento vuoto mantiene il valore attuale.
_usb_mbr_set_entry() {
  python3 - "$1" "$2" "${3:-}" "${4:-}" "${5:-}" <<'PY'
import struct, sys
p, num = sys.argv[1], int(sys.argv[2])
start_b, size_b, ptype = sys.argv[3], sys.argv[4], sys.argv[5]
with open(p, 'r+b') as f:
    mbr = bytearray(f.read(512))
    if len(mbr) < 512 or bytes(mbr[510:512]) != b'\x55\xaa':
        sys.exit(2)
    off = 446 + (num-1)*16
    cur_start, cur_size = struct.unpack('<II', bytes(mbr[off+8:off+16]))
    s0 = int(start_b) // 512 if start_b else cur_start
    z0 = int(size_b) // 512 if size_b else cur_size
    if s0 <= 0 or z0 <= 0:
        sys.exit(3)
    end = s0 + z0 - 1
    c = min(1023, end // (255*63))
    mbr[off+0] = 0x00
    mbr[off+1] = min(254, (end // 63) % 255)
    mbr[off+2] = (end % 63) + 1
    mbr[off+3] = min(255, end // (255*63))
    if ptype:
        mbr[off+4] = int(ptype, 16)
    mbr[off+5] = min(254, (end // 63) % 255)
    mbr[off+6] = ((c >> 2) & 0xC0) | (end % 63) + 1
    mbr[off+7] = c & 0xFF
    struct.pack_into('<II', mbr, off+8, s0, z0)
    f.seek(0)
    f.write(mbr)
PY
}

# _usb_mbr_set_size DEV|FILE NUM BYTES: variante che conserva inizio e tipo.
_usb_mbr_set_size() { _usb_mbr_set_entry "$1" "$2" "" "$3" ""; }

# usb_set_part_type DEV|FILE NUM TYPE_HEX: cambia solo il tipo MBR di una voce
# esistente; inizio, dimensione, flag di avvio e CHS restano invariati.
usb_set_part_type() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys
p, num, ptype = sys.argv[1], int(sys.argv[2]), sys.argv[3]
with open(p, 'r+b') as f:
    mbr = bytearray(f.read(512))
    if len(mbr) < 512 or bytes(mbr[510:512]) != b'\x55\xaa':
        sys.exit(2)
    off = 446 + (num - 1) * 16
    mbr[off + 4] = int(ptype, 16)
    f.seek(0)
    f.write(mbr)
PY
}

# usb_part_table DEV|FILE: "<numero> <inizio> <dimensione>" in byte, numerico.
usb_part_table() {
  _usb_mbr_entries "$1" 2>/dev/null | awk 'NF == 3'
}

# usb_part DEV N: nodo della partizione N (o FILE+N per i file immagine).
usb_part() {
  local dev="$1" n="$2" base
  if [ -b "$dev" ]; then
    base=$(basename "$(readlink -f "$dev")")
    case "$base" in
      *[0-9]) printf '%s' "${dev}p${n}" ;;
      *)      printf '%s' "${dev}${n}" ;;
    esac
  else
    printf '%s' "${dev}${n}"
  fi
}

# usb_part_gap DEV N: byte liberi dopo la partizione N.
usb_part_gap() {
  local dev="$1" n="$2" size row end
  size=$(usb_size_bytes "$dev") || return 1
  row=$(usb_part_table "$dev" | awk -v n="$n" '$1 == n')
  [ -n "$row" ] || return 1
  end=$(printf '%s\n' "$row" | awk '{print $2 + $3}')
  printf '%s' $(( size - end ))
}

# _usb_mbr_set_entry DEV|FILE NUM START_BYTES SIZE_BYTES TYPE: riscrive una
# usb_image_prefix_bytes FILE: fine della prima partizione (area di sistema).
usb_image_prefix_bytes() {
  local row
  row=$(usb_part_table "$1" | awk '$1 == 1')
  [ -n "$row" ] || return 1
  printf '%s\n' "$row" | awk '{print $2 + $3}'
}

# usb_masked_sha256 FILE LEN: sha256 dei primi LEN byte con la testina MBR
# (firma del disco 440..443 e voci di partizione 446..509) azzerata.
usb_masked_sha256() {
  python3 - "$1" "$2" <<'PY'
import hashlib, sys
p, n = sys.argv[1], int(sys.argv[2])
h = hashlib.sha256()
with open(p, 'rb') as f:
    left = n
    while left > 0:
        chunk = bytearray(f.read(min(1 << 20, left)))
        if not chunk:
            break
        if n - left < 512:
            for i in range(440, 510):
                if i < len(chunk):
                    chunk[i] = 0
        h.update(chunk)
        left -= len(chunk)
print(h.hexdigest())
PY
}

# usb_verify_prefix SORGENTE DESTINAZIONE [LEN]: confronto mascherato.
usb_verify_prefix() {
  local src="$1" dst="$2" len="${3:-}" a b
  [ -n "$len" ] || len=$(usb_image_prefix_bytes "$src") || return 1
  a=$(usb_masked_sha256 "$src" "$len") || return 1
  b=$(usb_masked_sha256 "$dst" "$len") || return 1
  [ -n "$a" ] && [ "$a" = "$b" ]
}

# usb_write FILE DEV: copia completa (immagine o ISO) sul dispositivo.
usb_write() {
  local src="$1" dst="$2"
  dd if="$src" of="$dst" bs=4M conv=fsync status=none || return 1
  sync
}

# usb_persist_create DEV|FILE [INIZIO] [DIMENSIONE]: crea ext4 NIGHTOS-PERSIST.
usb_persist_create() {
  local dev="$1" start="${2:-}" size="${3:-}" row
  if [ -z "$start" ] || [ -z "$size" ]; then
    row=$(usb_part_table "$dev" | awk '$1 == 2')
    [ -n "$row" ] || return 1
    start=$(printf '%s\n' "$row" | awk '{print $2}')
    size=$(printf '%s\n' "$row" | awk '{print $3}')
  fi
  command -v mke2fs >/dev/null 2>&1 || return 1
  mke2fs -q -t ext4 -F -b 4096 -L NIGHTOS-PERSIST -m 1 \
    -E offset="$start" "$dev" $(( size / 4096 )) >/dev/null 2>&1
}

# usb_expand_persist DEV: estende la partizione 2 a tutta la capacita' e
# ridimensiona il filesystem. Su un file immagine si estende solo la tabella.
usb_expand_persist() {
  local dev="$1" size row start csize newsize
  [ -w "$dev" ] || return 1
  size=$(usb_size_bytes "$dev") || return 1
  row=$(usb_part_table "$dev" | awk '$1 == 2')
  [ -n "$row" ] || return 1
  start=$(printf '%s\n' "$row" | awk '{print $2}')
  csize=$(printf '%s\n' "$row" | awk '{print $3}')
  # si lascia 1 MiB in fondo: spazio per la tabella di riserva, nessuno spreco
  newsize=$(( ((size - start) / 1048576) * 1048576 ))
  [ "$newsize" -gt 0 ] || return 1
  if [ $(( newsize - csize )) -lt 1048576 ]; then
    return 0            # occupa gia' tutta la chiavetta
  fi
  # con lo slot B in fondo al disco p2 non puo' crescere senza spostarlo
  if usb_part_table "$dev" | awk '$1 == 3 {found=1} END {exit !found}'; then
    return 0
  fi
  if [ -b "$dev" ]; then
    parted -s "$dev" unit s resizepart 2 100% >/dev/null 2>&1 || return 1
    partprobe "$dev" >/dev/null 2>&1 || true
    resize2fs "$(usb_part "$dev" 2)" >/dev/null 2>&1 || return 1
  else
    _usb_mbr_set_size "$dev" 2 "$newsize" || return 1
  fi
  sync
  return 0
}

# usb_write_adaptive SORGENTE DESTINAZIONE [PREFISSO]: copia solo l'area di
# sistema (MBR + slot A) e ricrea persistenza e slot B alla dimensione reale
# del supporto. Con tre partizioni p3 resta in fondo al disco e p2 occupa lo
# spazio intermedio: l'immagine non viene mai copiata per intero.
usb_write_adaptive() {
  local src="$1" dst="$2" prefix="${3:-}" row start size newsize
  local b_row b_size p3_start p3_size p2_start
  [ -n "$prefix" ] || prefix=$(usb_image_prefix_bytes "$src") || return 1
  size=$(usb_size_bytes "$dst") || return 1
  [ "$size" -gt "$prefix" ] || return 1
  dd if="$src" of="$dst" bs=1M count="$prefix" iflag=count_bytes \
     conv=notrunc status=none || return 1
  row=$(usb_part_table "$src" | awk '$1 == 2')
  [ -n "$row" ] || return 1
  p2_start=$(printf '%s\n' "$row" | awk '{print $2}')
  b_row=$(usb_part_table "$src" | awk '$1 == 3')
  if [ -n "$b_row" ]; then
    # immagine A/B: lo slot B mantiene la dimensione dell'immagine e va in fondo
    b_size=$(printf '%s\n' "$b_row" | awk '{print $3}')
    p3_start=$(( ((size - b_size) / 1048576) * 1048576 ))
    [ "$p3_start" -gt "$((p2_start + 1048576))" ] || return 1
    newsize=$(( p3_start - p2_start ))
    p3_size=$(( size - p3_start ))
    _usb_mbr_set_size "$dst" 2 "$newsize" || return 1
    # tipo 0x83 (Linux) e non 0x0c (FAT32 LBA): il firmware UEFI non elenca
    # lo slot B come seconda voce di avvio; il filesystem resta FAT32.
    _usb_mbr_set_entry "$dst" 3 "$p3_start" "$p3_size" 83 || return 1
    usb_persist_create "$dst" "$p2_start" "$newsize" || return 1
    usb_sysb_create "$dst" "$p3_start" "$p3_size" || return 1
  else
    newsize=$(( ((size - p2_start) / 1048576) * 1048576 ))
    [ "$newsize" -gt 0 ] || return 1
    _usb_mbr_set_size "$dst" 2 "$newsize" || return 1
    usb_persist_create "$dst" "$p2_start" "$newsize" || return 1
  fi
  sync
  return 0
}

# usb_mbr_add_partition DEV MIN_MB: aggiunge una partizione Linux nello spazio
# libero dopo l'ultima voce della tabella MBR e stampa "<numero> <inizio> <fine>"
# in byte. Non tocca le voci esistenti: scrive solo in uno slot libero, quindi
# nessun dato gia' presente puo' essere sovrascritto. Rifiuta (codice != 0) se:
#   * la tabella non e' MBR valida (firma 55AA);
#   * il disco usa GPT (voce protettiva 0xee): l'MBR non e' la tabella vera;
#   * non c'e' uno slot libero;
#   * lo spazio libero residuo e' minore di MIN_MB.
# L'inizio e' allineato a 1 MiB, come le partizioni create dall'immagine.
usb_mbr_add_partition() {
  local dev="$1" min_mb="${2:-512}"
  python3 - "$dev" "$min_mb" <<'PY'
import os, struct, sys

dev, min_mb = sys.argv[1], int(sys.argv[2])
with open(dev, 'r+b') as f:
    mbr = bytearray(f.read(512))
    if len(mbr) < 512 or bytes(mbr[510:512]) != b'\x55\xaa':
        print('tabella MBR non valida (firma 55AA assente)', file=sys.stderr)
        sys.exit(2)
    entries, last_end, free_slot = [], 0, 0
    for i in range(4):
        e = 446 + i * 16
        ptype = mbr[e + 4]
        start, size = struct.unpack('<II', bytes(mbr[e + 8:e + 16]))
        if ptype == 0xee:
            print('il disco usa GPT: la partizione va creata con parted', file=sys.stderr)
            sys.exit(3)
        # occupa spazio ogni voce con dimensione diversa da zero, anche se il
        # tipo e' 0: la ISO ibrida descrive se stessa con una voce non standard
        # e ignorarla farebbe partire la nuova partizione sopra l'ISO
        if size:
            entries.append((i + 1, start * 512, size * 512, ptype))
            last_end = max(last_end, (start + size) * 512)
        elif not ptype and not free_slot:
            free_slot = i + 1
    if not free_slot:
        print('nessuno slot libero nella tabella MBR (4 voci in uso)', file=sys.stderr)
        sys.exit(4)
    f.seek(0, os.SEEK_END)
    disk = f.tell()
    start = ((last_end + 1048575) // 1048576) * 1048576
    if start < 1048576:
        start = 1048576
    if start >= disk:
        print('nessuno spazio dopo l\'ultima partizione', file=sys.stderr)
        sys.exit(5)
    size = ((disk - start) // 512) * 512
    if size < min_mb * 1024 * 1024:
        print('spazio residuo %d MiB, minimo %d MiB' % (size // 1048576, min_mb),
              file=sys.stderr)
        sys.exit(6)
    e = 446 + (free_slot - 1) * 16
    s0, z0 = start // 512, size // 512
    end = s0 + z0 - 1
    mbr[e:e + 16] = bytes([
        0x00, 0xFE, 0xFF, 0xFF, 0x83, 0xFE, 0xFF, 0xFF,
    ]) + struct.pack('<II', s0, z0)
    f.seek(0)
    f.write(mbr)
    f.flush()
    os.fsync(f.fileno())
print(free_slot, start, start + size)
PY
}

# usb_wait_part DEV N [SEC]: attende il nodo della partizione N (partprobe puo'
# impiegare qualche istante, soprattutto su USB).
usb_wait_part() {
  local dev="$1" n="$2" secs="${3:-10}" i=0 part
  part=$(usb_part "$dev" "$n")
  while [ "$i" -lt $(( secs * 2 )) ]; do
    [ -b "$part" ] && { printf '%s' "$part"; return 0; }
    sleep 0.5
    i=$((i + 1))
  done
  return 1
}

# usb_format_at DEV OFFSET SIZE_BYTES: crea ext4 NIGHTOS-PERSIST all'offset
# indicato scrivendo direttamente sul dispositivo. Serve quando il nodo della
# nuova partizione non e' ancora visibile (BLKRRPART fallisce se una partizione
# del disco e' montata, come capita al boot): il filesystem e' comunque nel
# punto giusto e il kernel lo vede al riavvio successivo.
# usb_mke2fs: percorso di mke2fs. In Debian sta in /sbin, che non e' sempre
# nel PATH di chi lancia lo script: si cerca anche li' invece di rinunciare.
usb_mke2fs() {
  local p
  p=$(command -v mke2fs 2>/dev/null || true)
  [ -n "$p" ] || for p in /sbin/mke2fs /usr/sbin/mke2fs; do [ -x "$p" ] && break; done
  [ -x "$p" ] || return 1
  printf '%s' "$p"
}

usb_format_at() {
  local dev="$1" start="$2" size="$3" mk
  mk=$(usb_mke2fs) || return 1
  "$mk" -q -t ext4 -F -b 4096 -L NIGHTOS-PERSIST -m 1 \
    -E offset="$start" "$dev" $(( size / 4096 )) >/dev/null 2>&1
}

# usb_create_persist DEV [MIN_MB]: crea la partizione NIGHTOS-PERSIST nello
# spazio libero del disco e la formatta ext4. Stampa il dispositivo creato.
# Non modifica ne' cancella nessuna partizione esistente.
usb_create_persist() {
  local dev="$1" min_mb="${2:-512}" info slot start end part mk
  mk=$(usb_mke2fs) || { echo 'mke2fs non disponibile' >&2; return 1; }
  info=$(usb_mbr_add_partition "$dev" "$min_mb") || return 1
  slot=$(printf '%s\n' "$info" | awk '{print $1}')
  start=$(printf '%s\n' "$info" | awk '{print $2}')
  end=$(printf '%s\n' "$info" | awk '{print $3}')
  [ -n "$slot" ] && [ "$start" -gt 0 ] && [ "$end" -gt "$start" ] || return 1
  partprobe "$dev" >/dev/null 2>&1 || blockdev --rereadpt "$dev" >/dev/null 2>&1 || true
  part=$(usb_wait_part "$dev" "$slot" 6 2>/dev/null) || part=""
  if [ -n "$part" ] && [ -b "$part" ]; then
    "$mk" -q -t ext4 -F -b 4096 -L NIGHTOS-PERSIST -m 1 "$part" >/dev/null 2>&1 || {
      echo "mkfs.ext4 fallito su $part" >&2
      return 1
    }
  else
    # nodo non disponibile: si formatta direttamente alla posizione della voce
    usb_format_at "$dev" "$start" "$(( end - start ))" || {
      echo "mkfs.ext4 fallito su $dev all'offset $start" >&2
      return 1
    }
    part="${dev}${slot}"
  fi
  printf '%s' "$part"
}

# usb_sysb_create DEV INIZIO DIMENSIONE: FAT32 NIGHTOS-B alla fine del disco.
usb_sysb_create() {
  local dev="$1" start="$2" size="$3" part n
  command -v mkfs.vfat >/dev/null 2>&1 || return 1
  n=$(basename "$dev")
  case "$n" in *[0-9]) part="${dev}p3" ;; *) part="${dev}3" ;; esac
  partprobe "$dev" >/dev/null 2>&1 || blockdev --rereadpt "$dev" >/dev/null 2>&1 || true
  # senza il nodo della partizione non si formatta: meglio fermarsi che
  # scrivere un filesystem nella posizione sbagliata
  [ -b "$part" ] || return 1
  mkfs.vfat -F 32 -n NIGHTOS-B "$part" >/dev/null 2>&1 || return 1
  return 0
}

# usb_verify_structure iso|image DEV: controlla le strutture di avvio scritte.
usb_verify_structure() {
  local art="$1" dev="$2" row start label1 label2 label3 type2
  case "$art" in
    iso)
      dd if="$dev" bs=1 skip=32769 count=5 status=none 2>/dev/null | grep -q 'CD001'
      ;;
    image)
      row=$(usb_part_table "$dev" | awk '$1 == 1')
      [ -n "$row" ] || return 1
      start=$(printf '%s\n' "$row" | awk '{print $2}')
      label1=$(blkid -p -O "$start" -o value -s LABEL "$dev" 2>/dev/null || true)
      [ "$label1" = "NIGHTOS-SYS" ] || return 1
      row=$(usb_part_table "$dev" | awk '$1 == 2')
      [ -n "$row" ] || return 1
      start=$(printf '%s\n' "$row" | awk '{print $2}')
      label2=$(blkid -p -O "$start" -o value -s LABEL "$dev" 2>/dev/null || true)
      type2=$(blkid -p -O "$start" -o value -s TYPE "$dev" 2>/dev/null || true)
      [ "$label2" = "NIGHTOS-PERSIST" ] || return 1
      [ "$type2" = "ext4" ] || return 1
      row=$(usb_part_table "$dev" | awk '$1 == 3')
      [ -n "$row" ] || return 1
      start=$(printf '%s\n' "$row" | awk '{print $2}')
      label3=$(blkid -p -O "$start" -o value -s LABEL "$dev" 2>/dev/null || true)
      [ "$label3" = "NIGHTOS-B" ] || return 1
      # files di avvio sulla FAT di sistema
      if command -v mdir >/dev/null 2>&1; then
        row=$(usb_part_table "$dev" | awk '$1 == 1')
        start=$(printf '%s\n' "$row" | awk '{print $2}')
        mdir -b -i "$dev@@$start" ::/boot/grub/grub.cfg >/dev/null 2>&1 || return 1
      fi
      ;;
    *) return 1 ;;
  esac
}

# usb_refuse_reason DEV MIN_BYTES: stampa il motivo del rifiuto e torna 1 se il
# dispositivo non e' una chiavetta USB scrivibile con capacita' sufficiente.
usb_refuse_reason() {
  local dev="$1" min="$2" base size tran mnt p
  [ -b "$dev" ] || { printf '%s non e\xcc\x80 un dispositivo a blocchi' "$dev"; return 1; }
  base=$(basename "$(readlink -f "$dev")")
  if [ -e "/sys/class/block/$base/partition" ]; then
    printf '%s e\xcc\x80 una partizione: indicare il disco intero' "$dev"; return 1
  fi
  for p in $USB_EXCLUDED_PREFIXES; do
    case "$dev" in "$p"*) printf '%s rientra tra i prefissi esclusi (%s)' "$dev" "$p"; return 1 ;; esac
  done
  tran=$(lsblk -dno TRAN "$dev" 2>/dev/null | tr -d ' ')
  [ "$tran" = "${USB_REQUIRED_TRAN:-usb}" ] || {
    printf '%s non e\xcc\x80 un supporto %s (TRAN=%s)' "$dev" "${USB_REQUIRED_TRAN:-usb}" "${tran:-?}"; return 1; }
  size=$(usb_size_bytes "$dev") || { printf 'dimensione di %s non leggibile' "$dev"; return 1; }
  [ "$size" -ge "$min" ] || { printf '%s troppo piccolo: %s MiB (minimo %s MiB)' "$dev" "$((size/1024/1024))" "$((min/1024/1024))"; return 1; }
  mnt=$(lsblk -no MOUNTPOINT "$dev" 2>/dev/null | tr -d ' ' | grep -v '^$' | head -1)
  [ -z "$mnt" ] || { printf '%s ha partizioni montate (%s): smontare prima di scrivere' "$dev" "$mnt"; return 1; }
  return 0
}

# usb_show DEV: riepilogo del dispositivo prima della conferma.
usb_show() {
  local dev="$1" model size labels row start label
  model=$(lsblk -dno MODEL "$dev" 2>/dev/null | sed 's/ *$//')
  size=$(usb_size_bytes "$dev" 2>/dev/null || echo 0)
  printf '  dispositivo : %s%s\n' "$dev" "${model:+ ($model)}" >&2
  printf '  capacita\xcc\x80   : %s MiB\n' "$(( size / 1024 / 1024 ))" >&2
  while read -r row; do
    [ -n "$row" ] || continue
    start=$(printf '%s\n' "$row" | awk '{print $2}')
    label=$(blkid -p -O "$start" -o value -s LABEL "$dev" 2>/dev/null || true)
    printf '  partizione  : %s %s\n' "$(printf '%s\n' "$row" | awk '{print $1}')" "${label:-senza etichetta}" >&2
  done <<< "$(usb_part_table "$dev" 2>/dev/null || true)"
}

# usb_confirm DEV: richiede di digitare "<prefisso> <dispositivo>".
usb_confirm() {
  local dev="$1" answer
  printf 'Scrivere NightOS su %s? Digitare "%s %s" per confermare: ' \
    "$dev" "$USB_CONFIRM_PREFIX" "$dev" >&2
  read -r answer < /dev/tty || return 1
  [ "$answer" = "$USB_CONFIRM_PREFIX $dev" ]
}
