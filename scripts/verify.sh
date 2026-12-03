#!/usr/bin/env bash
# NightOS - verifica degli artefatti (senza avviare nulla)
set -Eeuo pipefail
# niente scripts/__pycache__: i controlli importano i moduli della suite QEMU
export PYTHONDONTWRITEBYTECODE=1

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# configurazione centrale: nomi degli artefatti e aree di lavoro
. "$PROJECT_DIR/scripts/lib/config.sh"
nightos_config_load || { printf 'verify: configurazione centrale non valida\n' >&2; exit 1; }
IMG="${IMG:-$(nightos_artifact_path image)}"
# ROOTFS sovrascrivibile: utile per verificare un rootfs alternativo (per esempio
# un albero estratto dal squashfs senza ricostruire tutto)
ROOTFS="${ROOTFS:-$NIGHTOS_BUILD/rootfs}"
IINIT="$PROJECT_DIR/build/initramfs/root/init"
INITRD="$NIGHTOS_BUILD/initramfs/initrd.img"
SQUASH="$NIGHTOS_BUILD/squashfs/nightos.squashfs"
LOGDIR="$NIGHTOS_LOGS"
REPORT="$LOGDIR/verify-report.txt"
mkdir -p "$LOGDIR"

PASS=0; FAIL=0; WARN=0
ok()   { printf '  \033[1;32mPASS\033[0m  %s\n' "$*"; PASS=$((PASS+1)); }
ko()   { printf '  \033[1;31mFAIL\033[0m  %s\n' "$*"; FAIL=$((FAIL+1)); }
wa()   { printf '  \033[1;33mWARN\033[0m  %s\n' "$*"; WARN=$((WARN+1)); }
hdr()  { printf '\n\033[1;34m== %s ==\033[0m\n' "$*"; }

{
hdr "Artefatti"
for f in "$IMG" "$SQUASH" "$INITRD"; do
  if [ -f "$f" ]; then ok "$(basename "$f"): $(du -h "$f" | cut -f1)"; else ko "$(basename "$f") assente"; fi
done

hdr "Kernel"
KVER=$(cat "$PROJECT_DIR/build/initramfs/kernel-version" 2>/dev/null || echo "")
if [ -n "$KVER" ] && [ -f "$ROOTFS/boot/vmlinuz-$KVER" ]; then
  ok "vmlinuz-$KVER presente"
  if [ -d "$ROOTFS/lib/modules/$KVER" ]; then ok "moduli per $KVER presenti"; else ko "moduli per $KVER assenti"; fi
  info=$(file -b "$ROOTFS/boot/vmlinuz-$KVER")
  case "$info" in *bzImage*) ok "formato bzImage";; *) ko "formato kernel inatteso: $info";; esac
  case "$info" in *"EFI"*) ok "kernel con entry point EFI (stub UEFI)";; *) wa "kernel senza entry point EFI";; esac
else
  ko "kernel non trovato"
fi

hdr "Menu di avvio (due modalita')"
MENU="$PROJECT_DIR/config/grub/grub.cfg"
if [ -f "$MENU" ]; then
  entries=$(grep -c '^menuentry' "$MENU" || true)
  [ "$entries" = "2" ] && ok "menu principale: esattamente 2 voci" || ko "menu principale: $entries voci (attese 2)"
  grep -q 'Boot NightOS in RAM (default)' "$MENU" \
    && ok "voce 1: 'Boot NightOS in RAM (default)' (inglese predefinito)" || ko "voce di avvio in RAM assente"
  grep -q 'Boot NightOS from USB' "$MENU" \
    && ok "voce 2: 'Boot NightOS from USB'" || ko "voce di avvio da USB assente"
  grep -q 'NIGHTOS-LANG-IT' "$MENU" \
    && ok "menu: voci italiane selezionate dalla lingua scelta" || ko "menu senza supporto alla lingua scelta"
  grep -q 'nightos.ram=yes' "$MENU" && ok "modalita' RAM richiesta (nightos.ram=yes)" || ko "parametro nightos.ram=yes assente"
  grep -q 'nightos.ram=no' "$MENU"  && ok "modalita' USB richiesta (nightos.ram=no)"  || ko "parametro nightos.ram=no assente"
  grep -q 'nightos.persistence=auto' "$MENU" && ok "persistenza attiva in entrambe le voci" || ko "persistenza non richiesta dal menu"
  grep -qE '^[[:space:]]*set default=0' "$MENU" && ok "default: prima voce (avvio in RAM)" || ko "default non impostato sulla prima voce"
  to=$(sed -n 's/^[[:space:]]*set timeout=\([0-9]*\).*/\1/p' "$MENU" | head -1)
  [ -n "$to" ] && ok "timeout: ${to}s" || ko "timeout non impostato"
  if grep -qiE '^menuentry .*(diagnost|recuper|rescue|memtest|emergenz)' "$MENU"; then
    ko "il menu principale contiene voci di diagnostica/recupero"
  else
    ok "nessuna voce di diagnostica nel menu principale"
  fi
  grep -q 'recovery.cfg' "$MENU" && ok "menu principale: indica la procedura di recupero" \
                                   || wa "menu principale: nessun riferimento a recovery.cfg"
fi
# Il parser di GRUB rifiuta "if [ a ] && [ b ]": un solo errore di sintassi
# rompe la struttura degli if e rende incondizionate le voci successive (per
# esempio i titoli italiani sul sistema inglese).
if command -v grub-script-check >/dev/null 2>&1; then
  bad=0
  for g in "$PROJECT_DIR"/config/grub/*.cfg; do
    grub-script-check "$g" >/dev/null 2>&1 || bad=$((bad + 1))
  done
  [ "$bad" -eq 0 ] && ok "menu GRUB: sintassi valida (grub-script-check)" \
                   || ko "menu GRUB: $bad file con errori di sintassi"
fi
REC="$PROJECT_DIR/config/grub/recovery.cfg"
if [ -f "$REC" ]; then
  r=$(grep -c '^menuentry' "$REC" || true)
  [ "$r" -ge 3 ] && ok "recovery.cfg: $r voci di recupero (fuori dal menu principale)" \
                  || ko "recovery.cfg: solo $r voci"
  grep -q 'nightos.rescue=1' "$REC" && ok "recupero: shell di emergenza (nightos.rescue=1)" || ko "recupero: shell di emergenza assente"
  grep -q 'nightos.fsck=1' "$REC"    && ok "recupero: controllo della persistenza (nightos.fsck=1)" || wa "recupero: voce fsck assente"
  grep -q 'configfile' "$REC"        && ok "recupero: ritorno al menu principale" || ko "recupero: nessun ritorno al menu"
else
  ko "recovery.cfg assente"
fi
ISOM="$PROJECT_DIR/config/grub/grub-iso.cfg"
if [ -f "$ISOM" ]; then
  e=$(grep -c '^menuentry' "$ISOM" || true)
  [ "$e" = "2" ] && ok "menu ISO: esattamente 2 voci" || ko "menu ISO: $e voci (attese 2)"
fi
EMB="$PROJECT_DIR/config/grub/embedded.cfg"
if grep -qs 'NIGHTOS-SYS' "$EMB"; then
  ok "embedded.cfg: ricerca del supporto per etichetta"
else
  ko "embedded.cfg senza ricerca per etichetta"
fi

hdr "Initramfs"
if [ -f "$INITRD" ]; then
  if gzip -t "$INITRD" 2>/dev/null; then ok "archivio gzip integro"; else ko "archivio gzip danneggiato"; fi
  # una sola estrazione dell'elenco: grep -q su pipe fa SIGPIPE a cpio e con
  # pipefail il test risulterebbe fallito in modo casuale
  ILIST=$(mktemp)
  gzip -dc "$INITRD" | cpio -t --quiet 2>/dev/null > "$ILIST" || true
  n=$(wc -l < "$ILIST")
  [ "$n" -gt 100 ] && ok "elementi cpio: $n" || ko "archivio cpio sospetto ($n elementi)"
  if grep -qxE '(\./)?init' "$ILIST"; then ok "/init presente"; else ko "/init assente"; fi
  if grep -q 'squashfs\.ko' "$ILIST"; then ok "modulo squashfs incluso"; else ko "modulo squashfs assente"; fi
  if grep -q 'overlay\.ko' "$ILIST"; then ok "modulo overlay incluso"; else ko "modulo overlay assente"; fi
  if grep -q 'usb-storage\.ko' "$ILIST"; then ok "modulo usb-storage incluso"; else ko "modulo usb-storage assente"; fi
  if grep -q 'ext4\.ko' "$ILIST"; then ok "modulo ext4 incluso"; else ko "modulo ext4 assente"; fi
  # isofs: senza il driver il supporto ottico (ISO) non e' montabile
  if grep -q 'isofs\.ko' "$ILIST"; then ok "modulo isofs incluso (avvio da ISO)"; else ko "modulo isofs assente: la ISO non sarebbe avviabile"; fi
  if grep -q 'xhci' "$ILIST"; then ok "modulo xHCI incluso"; else ko "modulo xHCI assente"; fi
  # input USB: senza hid-generic la tastiera USB non produce eventi, nemmeno
  # nella shell di recupero dell'initramfs (primo avvio: tastiera inutilizzabile)
  for m in usbhid hid-generic evdev; do
    if grep -q "$m\.ko" "$ILIST"; then ok "modulo $m incluso"; else ko "modulo $m assente"; fi
  done
  # exFAT non serve al supporto NightOS e il suo driver genera errori su
  # partizioni estranee: non deve essere presente
  if grep -q 'exfat\.ko' "$ILIST"; then
    ko "modulo exfat incluso: non serve e sporca il log con errori su partizioni interne"
  else
    ok "modulo exfat non incluso (nessun probing exFAT)"
  fi
  rm -f "$ILIST"
fi

hdr "Squashfs"
if [ -f "$SQUASH" ]; then
  if unsquashfs -s "$SQUASH" >/dev/null 2>&1; then ok "squashfs leggibile"; else ko "squashfs non leggibile"; fi
  unsquashfs -s "$SQUASH" 2>/dev/null | grep -E 'Compression|Filesystem size' | sed 's/^/        /'
  # una sola scansione dell'archivio (e' grande): il grep -q su pipe darebbe
  # SIGPIPE a unsquashfs e con pipefail il test fallirebbe anche se presente
  SQLIST=$(mktemp)
  unsquashfs -ll "$SQUASH" > "$SQLIST" 2>/dev/null || true
  if grep -q 'usr/bin/Xorg' "$SQLIST"; then ok "Xorg presente nel sistema"; else ko "Xorg assente"; fi
  if grep -q 'usr/bin/xfce4-session' "$SQLIST"; then ok "xfce4-session presente"; else ko "xfce4-session assente"; fi
  if grep -q 'usr/sbin/lightdm' "$SQLIST"; then ok "lightdm presente"; else ko "lightdm assente"; fi
  if grep -q 'usr/bin/nmcli' "$SQLIST"; then ok "NetworkManager presente"; else ko "NetworkManager assente"; fi
  # l'elenco di unsquashfs prefissa i percorsi con "squashfs-root/" e aggiunge
  # " -> destinazione" ai collegamenti simbolici
  has_path() { grep -qE "squashfs-root/$1( -> |\$)" "$SQLIST"; }
  # configurazione minimale: le tre applicazioni richieste ci devono essere
  for b in usr/bin/librewolf usr/bin/nemo usr/bin/konsole; do
    if has_path "$b"; then ok "${b##*/} presente"; else ko "${b##*/} assente"; fi
  done
  for d in usr/local/share/applications/librewolf.desktop usr/share/applications/nemo.desktop \
           usr/share/applications/org.kde.konsole.desktop; do
    if has_path "$d"; then ok "voce di menu ${d##*/}"; else ko "voce di menu ${d##*/} assente"; fi
  done
  # suite office: motore e sei voci di menu dentro l'immagine squashfs
  if has_path usr/lib/libreoffice/program/soffice.bin; then
    ok "soffice.bin presente nell'immagine"
  else
    ko "soffice.bin assente dall'immagine"
  fi
  for d in libreoffice-writer libreoffice-calc libreoffice-impress \
           libreoffice-draw libreoffice-base libreoffice-math; do
    if has_path "usr/share/applications/$d.desktop"; then
      ok "voce di menu $d.desktop"
    else
      ko "voce di menu $d.desktop assente"
    fi
  done
  # ... e nessun doppione delle stesse funzioni
  for b in usr/bin/thunar usr/bin/xfce4-terminal usr/bin/mousepad usr/bin/file-roller \
           usr/bin/gparted usr/bin/git usr/bin/htop usr/bin/xfce4-screenshooter \
           usr/bin/xfce4-appfinder usr/bin/blueman-manager usr/bin/firefox-esr; do
    if has_path "$b"; then ko "${b##*/} presente: non deve essere nel sistema minimale"; else ok "${b##*/} assente (nessun doppione)"; fi
  done
  if grep -q 'lib/firmware/ath12k' "$SQLIST"; then ok "firmware ath12k incluso"; else wa "firmware ath12k non incluso"; fi
  # firmware Wi-Fi: Intel, Atheros, Realtek, Broadcom, MediaTek
  for p in firmware-iwlwifi firmware-atheros firmware-realtek firmware-brcm80211 firmware-mediatek; do
    if grep -q "^Package: $p$" "$ROOTFS/var/lib/dpkg/status" 2>/dev/null; then
      ok "firmware Wi-Fi: $p"
    else
      ko "firmware Wi-Fi mancante: $p"
    fi
  done
  nb=$(ls "$ROOTFS/lib/firmware/brcm"/brcmfmac*.bin 2>/dev/null | wc -l)
  [ "${nb:-0}" -ge 10 ] && ok "firmware Broadcom installato ($nb file brcmfmac)" \
                        || ko "firmware Broadcom quasi assente ($nb file)"
  nm=$(ls "$ROOTFS/lib/firmware/mediatek"/mt79* 2>/dev/null | wc -l)
  [ "${nm:-0}" -ge 2 ] && ok "firmware MediaTek installato ($nm file mt79xx)" \
                        || ko "firmware MediaTek assente (Wi-Fi mt7921/mt7922)"
  # firmware GPU: senza questi file la GPU resta senza KMS (solo vesa/fbdev)
  for p in firmware-amd-graphics firmware-intel-graphics firmware-nvidia-graphics; do
    if grep -q "^Package: $p$" "$ROOTFS/var/lib/dpkg/status" 2>/dev/null; then
      ok "firmware GPU: $p"
    else
      ko "firmware GPU mancante: $p"
    fi
  done
  ni=$(ls "$ROOTFS/lib/firmware/i915"/*.bin 2>/dev/null | wc -l)
  [ "${ni:-0}" -ge 20 ] && ok "firmware Intel i915 ($ni file)" \
                         || ko "firmware Intel i915 quasi assente ($ni file)"
  nx=$(ls "$ROOTFS/lib/firmware/xe"/*.bin 2>/dev/null | wc -l)
  [ "${nx:-0}" -ge 1 ] && ok "firmware Intel xe ($nx file)" || wa "firmware Intel xe assente (GPU Arc)"
  nv=$(find "$ROOTFS/lib/firmware/nvidia" -name '*.bin' 2>/dev/null | wc -l)
  [ "${nv:-0}" -ge 10 ] && ok "firmware NVIDIA/nouveau ($nv file)" \
                         || ko "firmware NVIDIA quasi assente ($nv file)"
  na=$(ls "$ROOTFS/lib/firmware/amdgpu"/*.bin 2>/dev/null | wc -l)
  [ "${na:-0}" -ge 100 ] && ok "firmware AMDGPU ($na file)" || ko "firmware AMDGPU quasi assente ($na file)"
  rm -f "$SQLIST"
fi

hdr "Rilevamento del supporto Live (init)"
INITSRC="$PROJECT_DIR/config/initramfs/init"
# Il rilevamento deve usare etichette e classi sysfs e non toccare il disco
# interno; ogni mount deve dichiarare il filesystem (niente autodetect).
for pat in dev_is_medium medium_candidates mount_type_for 'modprobe' 'hid-generic'; do
  if grep -q -- "$pat" "$INITSRC"; then ok "init: $pat presente"; else ko "init: $pat assente"; fi
done
if grep -q 'scan_for_squashfs' "$INITSRC"; then
  ko "init: resta la scansione con autodetect (monta partizioni interne)"
else
  ok "init: nessuna scansione con autodetect del filesystem"
fi
if grep -q 'exfat' "$INITSRC"; then
  ko "init: riferimenti a exFAT"
else
  ok "init: nessun riferimento a exFAT"
fi
if grep -q '"/usb"' "$INITSRC"; then ok "init: supporti limitati a USB/ottici/rimovibili"; else ko "init: filtro dei supporti assente"; fi

hdr "Rete"
if grep -qs 'udp sport 67 udp dport 68 accept' "$PROJECT_DIR/config/system/nftables/nightos.nft"; then
  ok "firewall: risposta DHCP client consentita (67 -> 68)"
else
  ko "firewall: risposta DHCP client non consentita"
fi
if grep -qs 'udp dport 547 accept' "$PROJECT_DIR/config/system/nftables/nightos.nft"; then
  ok "firewall: DHCPv6 consentito"
else
  wa "firewall: DHCPv6 non consentito"
fi
for s in NetworkManager.service wpa_supplicant.service; do
  case "$s" in
    NetworkManager.service)
      [ -e "$ROOTFS/etc/systemd/system/multi-user.target.wants/$s" ] && ok "$s abilitato" || ko "$s non abilitato" ;;
    wpa_supplicant.service)
      # il mascheramento e' un link a /dev/null: -e lo seguirebbe, serve -L
      [ -L "$ROOTFS/etc/systemd/system/wpa_supplicant.service" ] && ok "$s mascherato (NM gestisce il Wi-Fi)" \
        || wa "$s non mascherato" ;;
  esac
done

hdr "Strumenti di persistenza nell'initramfs"
# l'elenco si legge tutto: con "grep -q" in pipe gzip riceverebbe SIGPIPE e
# pipefail farebbe fallire il controllo anche quando il file c'e'
INITRD_LIST=$(gzip -dc "$PROJECT_DIR/build/initramfs/initrd.img" 2>/dev/null | cpio -t --quiet 2>/dev/null || true)
case "$INITRD_LIST" in
  *resize2fs*) ok "resize2fs presente (espansione della persistenza al riavvio)" ;;
  *) ko "resize2fs assente dall'initramfs: la persistenza non potrebbe essere allargata" ;;
esac
case "$INITRD_LIST" in
  *fsck.ext4*) ok "fsck.ext4 presente (controllo della persistenza su richiesta)" ;;
  *) ko "fsck.ext4 assente dall'initramfs" ;;
esac

hdr "Immagine disco"
if [ -f "$IMG" ]; then
  sig=$(od -A n -t x1 -j 510 -N 2 "$IMG" | tr -d ' \n')
  [ "$sig" = "55aa" ] && ok "firma di avvio MBR (55AA) valida" || ko "firma MBR assente ($sig)"
  part=$(parted -s "$IMG" unit MiB print)
  echo "$part" | grep -q 'fat32' && ok "tabella partizioni MBR leggibile" || ko "tabella partizioni illeggibile"
  echo "$part" | sed 's/^/        /'
  # layout a tre partizioni: slot A con /boot, dati, slot B in fondo al disco
  npart=$(echo "$part" | grep -cE '^ [0-9]+ ')
  if [ "${npart:-0}" = "3" ]; then
    ok "tre partizioni: slot A (avvio+sistema), dati, slot B"
  else
    ko "partizioni presenti: $npart (attese 3)"
  fi
  OFF1=$((1*1024*1024))
  sys_mb=$(echo "$part" | awk '/^ 1 /{gsub("MiB","",$4); print int($4)}')
  persist_mb=$(echo "$part" | awk '/^ 2 /{gsub("MiB","",$4); print int($4)}')
  sysb_mb=$(echo "$part" | awk '/^ 3 /{gsub("MiB","",$4); print int($4)}')
  OFF2=$((OFF1 + sys_mb*1024*1024))
  OFF3=$((OFF2 + persist_mb*1024*1024))
  l1=$(blkid -p -O "$OFF1" -o value -s LABEL "$IMG" 2>/dev/null || true)
  l2=$(blkid -p -O "$OFF2" -o value -s LABEL "$IMG" 2>/dev/null || true)
  l3=$(blkid -p -O "$OFF3" -o value -s LABEL "$IMG" 2>/dev/null || true)
  t1=$(blkid -p -O "$OFF1" -o value -s TYPE  "$IMG" 2>/dev/null || true)
  t2=$(blkid -p -O "$OFF2" -o value -s TYPE  "$IMG" 2>/dev/null || true)
  t3=$(blkid -p -O "$OFF3" -o value -s TYPE  "$IMG" 2>/dev/null || true)
  [ "$l1" = "NIGHTOS-SYS" ] && ok "partizione 1: $t1 LABEL=$l1 (avvio + slot A)" || ko "partizione 1: LABEL=$l1 (attesa NIGHTOS-SYS)"
  [ "$l2" = "NIGHTOS-PERSIST" ] && ok "partizione 2: $t2 LABEL=$l2 (dati)" || ko "partizione 2: LABEL=$l2 (attesa NIGHTOS-PERSIST)"
  [ "$t2" = "ext4" ] && ok "persistenza in ext4 (journal, nessuno swap)" || ko "persistenza: filesystem $t2 (atteso ext4)"
  [ "$l3" = "NIGHTOS-B" ] && ok "partizione 3: $t3 LABEL=$l3 (slot B per gli aggiornamenti)" || ko "partizione 3: LABEL=$l3 (attesa NIGHTOS-B)"
  # le FAT devono essere limitate alla propria partizione (mformat -T): se no,
  # il filesystem sborda e sovrascrive la partizione successiva
  fs_sec=$(LC_ALL=C minfo -i "$IMG@@$OFF1" 2>/dev/null | sed -n 's/.*-T \([0-9]*\).*/\1/p')
  want_sec=$(( sys_mb * 2048 ))
  if [ "${fs_sec:-0}" = "$want_sec" ]; then
    ok "partizione 1: FAT limitata alla partizione ($fs_sec settori)"
  else
    ko "partizione 1: FAT non limitata ($fs_sec settori, attesi $want_sec)"
  fi
  fs3_sec=$(LC_ALL=C minfo -i "$IMG@@$OFF3" 2>/dev/null | sed -n 's/.*-T \([0-9]*\).*/\1/p')
  want3_sec=$(( sysb_mb * 2048 ))
  if [ "${fs3_sec:-0}" = "$want3_sec" ]; then
    ok "partizione 3: FAT limitata alla partizione ($fs3_sec settori)"
  else
    ko "partizione 3: FAT non limitata ($fs3_sec settori, attesi $want3_sec)"
  fi
  # contenuto: avvio e slot A nella prima partizione
  for f in boot/vmlinuz boot/initrd.img boot/grub/grub.cfg EFI/BOOT/BOOTX64.EFI \
           boot/kernel-version system/nightos.squashfs system/nightos.squashfs.sha256 \
           system/slot-state; do
    if mdir -b -i "$IMG@@$OFF1" "::/$f" >/dev/null 2>&1; then ok "sistema: /$f"; else ko "sistema: /$f mancante"; fi
  done
  IGRUB=$(mtype -i "$IMG@@$OFF1" ::/boot/grub/grub.cfg 2>/dev/null || true)
  imenu=$(printf '%s\n' "$IGRUB" | grep -c '^menuentry' || true)
  [ "$imenu" = "2" ] && ok "sistema: grub.cfg sulla chiavetta con 2 voci" \
                       || ko "sistema: grub.cfg con $imenu voci (attese 2)"
  case "$IGRUB" in *'Boot NightOS in RAM (default)'*) ok "sistema: modalita' RAM predefinita nel menu" ;; *) ko "sistema: menu senza avvio in RAM" ;; esac
  if mdir -b -i "$IMG@@$OFF1" ::/boot/grub/recovery.cfg >/dev/null 2>&1; then
    ok "sistema: recovery.cfg presente (recupero separato)"
  else
    ko "sistema: recovery.cfg assente dalla chiavetta"
  fi
  # la persistenza occupa tutto lo spazio tra i due slot
  img_mb=$(( $(stat -c %s "$IMG") / 1024 / 1024 ))
  atteso=$(( img_mb - sys_mb - sysb_mb - 2 ))
  delta=$(( persist_mb - atteso )); [ "$delta" -lt 0 ] && delta=$(( -delta ))
  if [ "$delta" -le 4 ]; then
    ok "persistenza: ${persist_mb} MiB, tutto lo spazio rimanente ($(( persist_mb * 100 / img_mb ))% dell'immagine)"
  else
    ko "persistenza: ${persist_mb} MiB, attesi ~${atteso} MiB"
  fi
  # il sistema deve stare nella sua partizione con margine per l'aggiornamento
  sq_mb=$(( $(stat -c %s "$PROJECT_DIR/build/squashfs/nightos.squashfs") / 1024 / 1024 ))
  if [ "$sys_mb" -ge $(( sq_mb + 96 )) ]; then
    ok "partizione 1: ${sys_mb} MiB (squashfs ${sq_mb} MiB + $(( sys_mb - sq_mb )) MiB per avvio e kernel)"
  else
    ko "partizione 1 troppo piccola: ${sys_mb} MiB per squashfs ${sq_mb} MiB"
  fi
  # lo slot B deve poter contenere un'immagine completa (con margine di crescita)
  if [ "$sysb_mb" -ge $(( sq_mb + 32 )) ]; then
    ok "partizione 3: ${sysb_mb} MiB (immagine ${sq_mb} MiB + $(( sysb_mb - sq_mb )) MiB di margine)"
  else
    ko "slot B troppo piccolo: ${sysb_mb} MiB per immagine ${sq_mb} MiB"
  fi
  # stato A/B iniziale: slot A attivo e confermato, nessun tentativo in corso
  ST=$(mtype -i "$IMG@@$OFF1" ::/system/slot-state 2>/dev/null || true)
  if printf '%s' "$ST" | grep -q '^active=a$' && printf '%s' "$ST" | grep -q '^known_good=a$'; then
    ok "stato slot: A attivo e confermato ($(printf '%s' "$ST" | tr '\n' ' '))"
  else
    ko "stato slot assente o non valido sulla chiavetta"
  fi
  # verifica core.img nel MBR (deve iniziare al settore 1)
  CORE="$PROJECT_DIR/build/core.img"
  if [ -f "$CORE" ]; then
    core_size=$(stat -c %s "$CORE")
    if cmp -s -n "$core_size" "$CORE" <(dd if="$IMG" bs=512 skip=1 count=$(( (core_size + 511) / 512 )) status=none); then
      ok "core.img scritto nel settore 1 (${core_size} byte verificati)"
    else
      ko "core.img diverso da quello generato (avvio BIOS a rischio)"
    fi
  else
    wa "core.img non conservato in build/: confronto non possibile"
  fi
  # tabella partizioni non sovrascritta da boot.img
  if [ "$(od -A n -t x1 -j 450 -N 1 "$IMG" | tr -d ' \n')" != "00" ]; then
    ok "tabella partizioni preservata dopo boot.img"
  else
    ko "tabella partizioni presumibilmente sovrascritta"
  fi
fi

hdr "ISO ibrida (BIOS + UEFI)"
ISO="$(nightos_artifact_path iso)"
if [ -f "$ISO" ]; then
  ok "ISO presente: $(stat -c %s "$ISO") byte"
  ISO_LIST=$(xorriso -indev "$ISO" -find / -type f -exec lsdl 2>/dev/null || true)
  # NB: niente `echo | grep -q` (SIGPIPE con pipefail su liste lunghe): case glob.
  case "$ISO_LIST" in *"/boot/vmlinuz"*)          ok "ISO: kernel presente" ;;    *) ko "ISO: kernel assente" ;; esac
  case "$ISO_LIST" in *"/boot/initrd.img"*)       ok "ISO: initramfs presente" ;; *) ko "ISO: initramfs assente" ;; esac
  case "$ISO_LIST" in *"/system/nightos.squashfs"*) ok "ISO: squashfs presente" ;; *) ko "ISO: squashfs assente" ;; esac
  case "$ISO_LIST" in *"/boot/grub/grub.cfg"*)    ok "ISO: grub.cfg presente" ;;  *) ko "ISO: grub.cfg assente" ;; esac
  case "$ISO_LIST" in *"/boot/grub/recovery.cfg"*) ok "ISO: recovery.cfg presente" ;; *) ko "ISO: recovery.cfg assente" ;; esac
  TORITO=$(xorriso -indev "$ISO" -report_el_torito plain 2>/dev/null || true)
  case "$TORITO" in *[Bb][Ii][Oo][Ss]*) ok "ISO: avvio BIOS (El Torito)" ;; *) ko "ISO: manca l'avvio BIOS" ;; esac
  case "$TORITO" in *[Uu][Ee][Ff][Ii]*) ok "ISO: avvio UEFI" ;;              *) ko "ISO: manca l'avvio UEFI" ;; esac
  [ -f "$ISO.sha256" ] && ( cd "$(dirname "$ISO")" && sha256sum -c "$(basename "$ISO").sha256" >/dev/null 2>&1 ) \
    && ok "checksum ISO valido" || wa "checksum ISO assente o non valido"
else
  wa "ISO assente (build.sh iso non eseguito)"
fi

hdr "Checksum"
for f in "$IMG.sha256" "$SQUASH.sha256"; do
  if [ -f "$f" ]; then
    ( cd "$(dirname "$f")" && sha256sum -c "$(basename "$f")" >/dev/null 2>&1 ) \
      && ok "checksum valido: $(basename "$f")" || ko "checksum NON valido: $(basename "$f")"
  else
    wa "checksum assente: $(basename "$f")"
  fi
done

hdr "Sistema di aggiornamento"
for f in nightos-update nightos-upgrade nightos-version nightos-boot-sync nightos-mkinitramfs; do
  if [ -x "$ROOTFS/usr/local/sbin/$f" ]; then ok "comando $f"; else ko "comando $f mancante"; fi
done
if [ -f "$ROOTFS/etc/nightos-release" ] && grep -qx "NIGHTOS_VERSION=${NIGHTOS_VERSION}" "$ROOTFS/etc/nightos-release"; then
  ok "/etc/nightos-release: $(grep '^NIGHTOS_VERSION' "$ROOTFS/etc/nightos-release" | cut -d= -f2)"
else
  ko "/etc/nightos-release mancante o senza versione"
fi
MANIFEST="$ROOTFS/usr/share/nightos/manifest.sha256"
if [ -s "$MANIFEST" ]; then
  ok "manifest dei componenti ($(wc -l < "$MANIFEST") voci)"
  miss=0
      while read -r _sum path; do
      [ -f "$ROOTFS$path" ] || miss=$((miss + 1))
    done < "$MANIFEST"
  [ "$miss" -eq 0 ] && ok "tutti i componenti del manifest presenti" \
                    || ko "$miss componenti del manifest assenti"
  if [ -x "$PROJECT_DIR/build/rootfs/usr/local/sbin/nightos-storage" ]; then
    ok "comando nightos-storage installato nel sistema"
  else
    ko "nightos-storage assente nel rootfs"
  fi
else
  ko "manifest dei componenti assente"
fi
if [ -f "$ROOTFS/usr/share/nightos/initramfs/init" ] \
   && cmp -s "$ROOTFS/usr/share/nightos/initramfs/init" "$PROJECT_DIR/config/initramfs/init"; then
  ok "init di emergenza identico a quello di build"
else
  ko "init di emergenza assente o diverso"
fi
r=$(grep -c '^menuentry' "$ROOTFS/usr/share/nightos/grub.cfg" 2>/dev/null || true)
if [ "$r" = "2" ]; then
  ok "grub.cfg di riferimento con 2 voci"
else
  ko "grub.cfg di riferimento con $r voci (attese 2)"
fi
if [ -f "$ROOTFS/usr/share/nightos/recovery.cfg" ]; then
  ok "recovery.cfg installato in /usr/share/nightos"
else
  ko "recovery.cfg non installato nel sistema"
fi
if [ -f "$ROOTFS/usr/local/lib/nightos/common.sh" ]; then
  ok "libreria condivisa /usr/local/lib/nightos/common.sh"
else
  ko "libreria condivisa assente"
fi
if [ -f "$ROOTFS/usr/share/nightos/initramfs-modules.list" ]; then
  ok "elenco moduli initramfs installato (unica sorgente)"
else
  ko "elenco moduli initramfs assente dal sistema"
fi

hdr "Robustezza: supporto, persistenza, rete"
# La ricerca per etichetta deve restare confinata ai dispositivi autorizzati:
# blkid -L/-U esamina ogni blocco del sistema, compresi i dischi interni.
# solo codice: i commenti possono citare il comando proibito senza usarlo
if grep -hqsE '^[^#]*(blkid -L|blkid -U)' "$PROJECT_DIR/config/initramfs/init" \
     "$ROOTFS/usr/local/lib/nightos/common.sh"; then
  ko "ricerca etichette globale (blkid -L/-U): puo' leggere i dischi interni"
else
  ok "etichette cercate solo tra i dispositivi autorizzati"
fi
if grep -qs 'authorized_devices\|authorized-devices' "$PROJECT_DIR/config/initramfs/init" && \
   grep -qs 'nightos_device_authorized' "$ROOTFS/usr/local/lib/nightos/common.sh"; then
  ok "filtro dei dispositivi (USB/ottici/rimovibili) presente in init e libreria"
else
  ko "filtro dei dispositivi autorizzati mancante"
fi
# L'elenco dei moduli non e' una tabella di dipendenze: nome distinto.
if [ -f "$PROJECT_DIR/build/initramfs/root/modules.list" ] && \
   [ ! -e "$PROJECT_DIR/build/initramfs/root/modules.order" ]; then
  ok "initramfs: elenco moduli in /modules.list"
else
  ko "initramfs: elenco moduli assente o ancora in /modules.order"
fi
if grep -hqsE '^[^#]*/modules\.order' "$PROJECT_DIR/build/initramfs/root/init" \
     "$ROOTFS/usr/local/sbin/nightos-mkinitramfs" 2>/dev/null; then
  ko "riferimenti residui a modules.order"
else
  ok "nessun riferimento residuo a modules.order"
fi
# fsck: prima si controlla in sola lettura, la riparazione e' esplicita.
if grep -qs '"\$FSCK" -n' "$PROJECT_DIR/build/initramfs/root/init" && \
   grep -qs 'fsck=repair' "$PROJECT_DIR/build/initramfs/root/init"; then
  ok "fsck: controllo in sola lettura, riparazione solo con nightos.fsck=repair"
else
  ko "politica fsck assente: rischio di riparazioni automatiche non richieste"
fi
# vfat senza codepage non si monta: errore reale gia' osservato in QEMU.
if ls "$PROJECT_DIR"/build/initramfs/root/lib/modules/*/kernel/fs/nls/nls_cp437.ko* >/dev/null 2>&1 \
   && ls "$PROJECT_DIR"/build/initramfs/root/lib/modules/*/kernel/fs/nls/nls_iso8859-1.ko* >/dev/null 2>&1; then
  ok "initramfs: nls_cp437 e nls_iso8859-1 presenti (montaggio vfat)"
else
  ko "initramfs: moduli nls per vfat assenti (FAT-fs: codepage not found)"
fi
if grep -qs 'usb-safe-remove' "$PROJECT_DIR/build/initramfs/root/init"; then
  ok "init dichiara se il supporto e' rimovibile (usb-safe-remove)"
else
  ko "manca la dichiarazione sulla rimozione sicura del supporto"
fi
# Avvio progressivo: l'immagine non viene copiata in RAM prima del mount. La
# copia bloccante di ~1 GiB era la causa degli avvii di molti minuti e occupava
# memoria non recuperabile (vedi README, modalita' RAM).
if grep -qs '/nightos/ram' "$IINIT" || grep -qs "caricamento dell.immagine di sistema in RAM" "$IINIT"; then
  ko "init contiene ancora la copia bloccante dell'immagine in tmpfs"
else
  ok "init: nessuna copia bloccante dell'immagine in RAM"
fi
if grep -qs 'progressivo' "$IINIT" && grep -qs 'loop,ro' "$IINIT"; then
  ok "init: squashfs montato dal supporto (caricamento progressivo)"
else
  ko "init: montaggio progressivo dell'immagine assente"
fi
if grep -qs 'il supporto resta necessario' "$IINIT"; then
  ok "init: dichiara che il supporto resta necessario (nessuna promessa di rimozione)"
else
  ko "init: dichiarazione sulla necessita' del supporto assente o incoerente"
fi
[ -x "$ROOTFS/usr/local/sbin/nightos-prefetch" ] \
  && ok "comando installato: nightos-prefetch" \
  || ko "nightos-prefetch assente dal sistema"
if [ -s "$ROOTFS/usr/share/nightos/prefetch.list" ]; then
  ok "elenco dei componenti da precaricare ($(wc -l < "$ROOTFS/usr/share/nightos/prefetch.list") file)"
else
  ko "prefetch.list assente o vuoto: nessun componente caldo da precaricare"
fi
if grep -qs 'IOSchedulingClass=idle' "$ROOTFS/etc/systemd/system/nightos-prefetch.service"; then
  ok "prefetch a priorita' I/O minima (idle)"
else
  ko "prefetch senza priorita' I/O minima: rallenterebbe il desktop"
fi
if grep -qs 'MemAvailable' "$ROOTFS/usr/local/sbin/nightos-prefetch"; then
  ok "prefetch con guardia sulla memoria disponibile"
else
  ko "prefetch senza guardia sulla memoria: rischio di saturare la RAM"
fi
if grep -qs 'TimeoutStartSec=infinity' "$ROOTFS/etc/systemd/system/nightos-prefetch.service"; then
  ok "prefetch senza limite di durata (supporto lento: la lettura non viene interrotta)"
else
  ko "prefetch con timeout: su una chiavetta lenta systemd interromperebbe la lettura"
fi
if [ -f "$ROOTFS/etc/systemd/system/nightos-prefetch.timer" ] && \
   grep -qs 'WantedBy=timers.target' "$ROOTFS/etc/systemd/system/nightos-prefetch.timer"; then
  ok "prefetch avviato da timer (il desktop non lo aspetta)"
else
  ko "timer del prefetch assente: il caricamento bloccherebbe l'avvio"
fi
# Profilo di memoria adattivo: l'initramfs sceglie low/balanced/max in base alla
# RAM totale rispetto alla dimensione dell'immagine, e il prefetch ne legge la
# riserva invece di usare una soglia fissa uguale per ogni macchina.
if grep -qs 'memory-profile' "$IINIT" && grep -qs 'prefetch-reserve-mb' "$IINIT"; then
  ok "init: profilo di memoria adattivo (low/balanced/max) in /run/nightos"
else
  ko "init: profilo di memoria mancante (soglia del prefetch uguale per tutti)"
fi
if grep -qs 'memory-profile' "$ROOTFS/usr/local/sbin/nightos-prefetch" \
   && grep -qs 'prefetch-reserve-mb' "$ROOTFS/usr/local/sbin/nightos-prefetch"; then
  ok "prefetch: riserva di memoria presa dal profilo, non fissa"
else
  ko "prefetch: riserva di memoria fissa, ignora il profilo"
fi
# Scritture raggruppate per la chiavetta: meno raffiche e coda piu' corta, il
# journal ext4 resta attivo (integrita' del filesystem invariata).
if grep -qs 'dirty_writeback_centisecs' "$ROOTFS/etc/sysctl.d/90-nightos-io.conf" 2>/dev/null; then
  ok "parametri di I/O: writeback raggruppato per il supporto USB"
else
  ko "parametri di I/O assenti: scritture piccole e frequenti sulla chiavetta"
fi
# Compositing: su un Live senza accelerazione costa CPU a ogni ridisegno di
# finestra. La configurazione di progetto lo tiene spento.
if grep -qs 'name="use_compositing" type="bool" value="false"' \
     "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml" 2>/dev/null; then
  ok "xfwm4: compositing disattivato (CPU libera per le applicazioni)"
else
  ko "xfwm4: compositing attivo o configurazione assente (costo CPU sul Live)"
fi

hdr "Aggiornamenti A/B"
# Un solo comando utente: 'update nightos'. Il motore e' separato e non si
# sovrappone a nessun comando Debian (la build si ferma se 'update' esiste gia').
if [ -x "$ROOTFS/usr/local/bin/update" ]; then
  if grep -qs 'nightos-update-system' "$ROOTFS/usr/local/bin/update"; then
    ok "comando 'update nightos' installato (inoltra al motore A/B)"
  else
    ko "comando update presente ma non collegato al motore A/B"
  fi
else
  ko "comando 'update' assente: sudo update nightos non funzionerebbe"
fi
conflict=""
for d in bin sbin usr/bin usr/sbin; do
  [ -e "$ROOTFS/$d/update" ] && conflict="$conflict /$d/update"
done
[ -z "$conflict" ] && ok "nessun conflitto con comandi 'update' di sistema" \
                   || ko "comandi in conflitto:$conflict"
if [ -x "$ROOTFS/usr/local/sbin/nightos-update-system" ]; then
  ok "motore di aggiornamento installato (nightos-update-system)"
else
  ko "motore di aggiornamento assente"
fi
if [ -s "$ROOTFS/usr/share/nightos/update/pubkey.pem" ] && \
   grep -qs 'BEGIN PUBLIC KEY' "$ROOTFS/usr/share/nightos/update/pubkey.pem"; then
  ok "chiave pubblica di verifica installata (solo materiale pubblico)"
else
  ko "chiave pubblica di aggiornamento assente: nessuna release verificabile"
fi
if grep -qs 'pkeyutl -verify' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'sha256sum -c' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: firma Ed25519 e SHA-256 verificate prima dell'installazione"
else
  ko "motore: controlli di firma/checksum mancanti"
fi
if grep -qs 'known_good' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: attivazione con slot noto buono e tentativi limitati"
else
  ko "motore: nessuna gestione di rollback (known_good)"
fi
if grep -qs 'slot-state' "$IINIT" && grep -qs 'known_good' "$IINIT"; then
  ok "init: selezione dello slot con contatore dei tentativi e rollback"
else
  ko "init: selezione A/B assente"
fi
if grep -qs 'known_good' "$IINIT" && grep -qs 'trials' "$IINIT"; then
  ok "init: il tentativo si consuma prima dell'avvio (nessun ciclo infinito)"
else
  ko "init: contatore dei tentativi non gestito"
fi
if [ -f "$ROOTFS/etc/systemd/system/nightos-slot-health.service" ] && \
   [ -L "$ROOTFS/etc/systemd/system/graphical.target.wants/nightos-slot-health.service" ]; then
  ok "conferma dello slot dopo il desktop (nightos-slot-health attivo)"
else
  ko "servizio di conferma dello slot assente o non abilitato"
fi
if [ -x "$ROOTFS/usr/local/sbin/nightos-migrate-ab" ]; then
  ok "migrazione A/B disponibile (nightos-migrate-ab)"
else
  ko "strumento di migrazione A/B assente"
fi
if grep -qs 'nightos-update-system' "$ROOTFS/usr/share/nightos/manifest.sha256" 2>/dev/null; then
  ok "manifest dei componenti: motore di aggiornamento incluso (--repair coerente)"
else
  ko "manifest dei componenti senza il motore di aggiornamento"
fi

# Catena di fiducia: la pubblica nell'immagine deve essere Ed25519 e identica a
# quella fidata del progetto; gli strumenti la verificano, non la presuppongono.
if [ -s "$ROOTFS/usr/share/nightos/update/pubkey.pem" ] && \
   [ -f "$PROJECT_DIR/config/system/update-pubkey.pem" ]; then
  if cmp -s "$ROOTFS/usr/share/nightos/update/pubkey.pem" "$PROJECT_DIR/config/system/update-pubkey.pem"; then
    ok "chiave pubblica dell'immagine identica a quella fidata del progetto"
  else
    ko "chiave pubblica dell'immagine diversa da config/system/update-pubkey.pem"
  fi
  if command -v openssl >/dev/null 2>&1; then
    if openssl pkey -pubin -in "$ROOTFS/usr/share/nightos/update/pubkey.pem" -noout -text 2>/dev/null \
         | head -1 | grep -q '^ED25519 Public-Key:'; then
      ok "chiave pubblica di aggiornamento Ed25519"
    else
      ko "chiave pubblica di aggiornamento non Ed25519"
    fi
  elif grep -qs '^MCowBQYDK2VwAyEA' "$ROOTFS/usr/share/nightos/update/pubkey.pem"; then
    ok "chiave pubblica di aggiornamento Ed25519 (SPKI)"
  else
    ko "chiave pubblica di aggiornamento non Ed25519"
  fi
fi
if grep -qs 'avvio di prova in sospeso' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'TRIALS" -eq 0' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: aggiornamento rifiutato durante un avvio di prova (slot noto buono protetto)"
else
  ko "motore: nessuna protezione dello slot noto buono durante un avvio di prova"
fi
if grep -qs 'state_validate' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'campo duplicato' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: stato degli slot e manifest validati in modo rigoroso"
else
  ko "motore: validazione di stato/manifest incompleta"
fi
if grep -qs 'TRUSTED_PUB' "$PROJECT_DIR/scripts/nightos-release.sh" && \
   grep -qs 'pkeyutl -verify -pubin -inkey "$TRUSTED_PUB"' "$PROJECT_DIR/scripts/nightos-release.sh"; then
  ok "release: firma verificata con la chiave pubblica fidata (non con una derivata)"
else
  ko "release: verifica della firma non ancorata alla chiave fidata"
fi
if grep -qs 'derived_pub' "$PROJECT_DIR/scripts/nightos-keys.sh" && \
   grep -qs 'same_pub' "$PROJECT_DIR/scripts/nightos-keys.sh"; then
  ok "chiavi: la pubblica viene derivata e confrontata prima dell'installazione"
else
  ko "chiavi: installazione della pubblica senza verifica"
fi
if grep -qs 'BEGIN .*PRIVATE KEY' "$PROJECT_DIR/.github/workflows/release.yml" && \
   grep -qsF "trap 'rm -rf \"\$KEYDIR\"' EXIT" "$PROJECT_DIR/.github/workflows/release.yml" && \
   grep -qs 'inputs.publish' "$PROJECT_DIR/.github/workflows/release.yml" && \
   grep -qs 'VERSION_RE' "$PROJECT_DIR/.github/workflows/release.yml"; then
  ok "workflow: chiave temporanea ripulita sempre, versione validata, pubblicazione manuale"
else
  ko "workflow di release incompleto o non sicuro"
fi
if grep -qs 'slot_valid "$(slot_path "$GOOD")"' "$IINIT"; then
  ok "init: rollback solo verso uno slot con immagine valida (nessun ciclo)"
else
  ko "init: rollback senza controllo di disponibilita' dello slot noto buono"
fi
# IPv6: ND/RA, DHCPv6 e PMTU sono necessari, non opzionali.
nft_missing=""
for pat in 'udp dport 546' 'udp dport 547' 'nd-router-advert' 'nd-neighbor-solicit' 'packet-too-big'; do
  grep -qs "$pat" "$PROJECT_DIR/config/system/nftables/nightos.nft" || nft_missing="$nft_missing $pat"
done
if [ -z "$nft_missing" ]; then
  ok "nftables: DHCPv4/DHCPv6, ND/RA e PMTU documentati e accettati"
else
  ko "nftables: regole IPv6 mancanti:$nft_missing"
fi
# Firmware per l'hardware moderno: audio DSP Intel e GSP NVIDIA (nouveau Turing+).
if [ -d "$ROOTFS/lib/firmware/intel/sof" ]; then
  ok "firmware Intel SOF (audio) installato"
else
  ko "firmware Intel SOF assente: audio non inizializzato su molti portatili"
fi
if ls -d "$ROOTFS"/lib/firmware/nvidia/*/ >/dev/null 2>&1; then
  ok "firmware NVIDIA GSP installato (nouveau su Turing e successivi)"
else
  wa "firmware NVIDIA GSP assente"
fi
if [ -d "$ROOTFS/usr/share/alsa/ucm2" ]; then
  ok "profili ALSA UCM installati"
else
  wa "profili ALSA UCM assenti"
fi

# Limite FAT32/ISO: 4 GiB per file, controllato prima di creare l'artefatto.
if grep -qs 'FAT32' "$PROJECT_DIR/scripts/mk-image.sh" && \
   grep -qs '4 GiB' "$PROJECT_DIR/scripts/mk-iso.sh"; then
  ok "controllo del limite di 4 GiB in mk-image e mk-iso"
else
  ko "manca il controllo del limite di 4 GiB"
fi
# Protezioni dei comandi distruttivi.
if grep -qs 'nightos_device_authorized' "$ROOTFS/usr/local/sbin/nightos-persist"; then
  ok "nightos-persist rifiuta i dischi non rimovibili"
else
  ko "nightos-persist senza filtro sui dischi interni"
fi
if grep -qs 'RESTORE' "$ROOTFS/usr/local/sbin/nightos-restore" && \
   grep -qs 'percorso assoluto' "$ROOTFS/usr/local/sbin/nightos-restore" && \
   grep -qs 'dry-run' "$ROOTFS/usr/local/sbin/nightos-restore"; then
  ok "nightos-restore: validazione archivio, dry-run e conferma"
else
  ko "nightos-restore senza validazione completa dell'archivio"
fi
if grep -qs 'part\b\|\.part' "$ROOTFS/usr/local/sbin/nightos-backup" && \
   grep -qs 'tar --zstd -tf' "$ROOTFS/usr/local/sbin/nightos-backup"; then
  ok "nightos-backup: scrittura atomica e verifica dell'archivio"
else
  ko "nightos-backup non atomico o non verificato"
fi
# il nome dell'account lo sceglie l'utente al primo avvio: un'esclusione scritta
# con un nome fisso (home/nightos) non esclude nulla sul sistema reale
if grep -qF 'home/*/.cache' "$ROOTFS/usr/local/sbin/nightos-backup"; then
  ok "nightos-backup: esclusioni valide per qualunque nome utente"
else
  ko "nightos-backup: esclusioni legate a un nome utente fisso"
fi
hdr "Diagnostica"
for c in nightos-doctor nightos-hw-report; do
  if [ -x "$ROOTFS/usr/local/sbin/$c" ]; then
    ok "$c installato ed eseguibile"
  else
    ko "$c assente da /usr/local/sbin"
  fi
done
if grep -qs 'nightos-doctor' "$ROOTFS/usr/share/nightos/manifest.sha256" && \
   grep -qs 'nightos-hw-report' "$ROOTFS/usr/share/nightos/manifest.sha256"; then
  ok "comandi diagnostici presenti nel manifest di integrita'"
else
  ko "comandi diagnostici assenti dal manifest"
fi

hdr "Regressioni dell'audit"
# /proc/sys/kernel/hotplug esiste solo con CONFIG_UEVENT_HELPER (non attivo nei
# kernel Debian 6.12): scriverci produceva "can't create ... nonexistent directory".
if grep -hqsE '^[^#]*/proc/sys/kernel/hotplug' "$PROJECT_DIR/config/initramfs/init" \
     "$ROOTFS/usr/share/nightos/initramfs/init"; then
  ko "init scrive in /proc/sys/kernel/hotplug (file assente nel kernel)"
else
  ok "init: nessuna scrittura in /proc/sys/kernel/hotplug"
fi
if grep -qs 'secondo tentativo' "$PROJECT_DIR/config/initramfs/init"; then
  ok "init: secondo tentativo di ricerca del supporto (nessun riavvio necessario)"
else
  ko "init: nessun secondo tentativo dopo la diagnostica"
fi
wait_s=$(sed -n 's/^PERSIST_WAIT=\([0-9]*\).*/\1/p' "$PROJECT_DIR/config/initramfs/init" | head -1)
if [ -n "$wait_s" ] && [ "$wait_s" -ge 20 ]; then
  ok "init: attesa della persistenza di ${wait_s}s (USB lente)"
else
  ko "init: attesa della persistenza troppo breve (${wait_s:-?}s)"
fi
# L'artefatto predefinito della scrittura deve preservare la persistenza: la ISO
# ibrida non ha NIGHTOS-PERSIST, quindi il predefinito non puo' essere "iso".
# --- espansione della persistenza: test funzionale ---------------------------
# Non controlli sul testo del codice: si costruisce un'immagine con tabella MBR
# reale (2 partizioni + spazio libero in fondo) e si eseguono le stesse funzioni
# che girano sulla chiavetta. parted e sfdisk lavorano anche sui file, quindi
# selezione della partizione, calcolo del residuo, resizepart e idempotenza sono
# verificati davvero, senza privilegi. Il ridimensionamento del filesystem
# richiede un nodo di partizione: e' coperto dalla scrittura reale (§15/§19).
command -v nightos_log  >/dev/null 2>&1 || nightos_log()  { :; }
command -v nightos_warn >/dev/null 2>&1 || nightos_warn() { :; }
command -v nightos_ok   >/dev/null 2>&1 || nightos_ok()   { :; }
command -v nightos_error >/dev/null 2>&1 || nightos_error() { :; }
# shellcheck source=lib/usb.sh
. "$PROJECT_DIR/scripts/lib/usb.sh"

usb_expand_test() {
  local img ro p1 p2 gap_before gap_after before after rc toolpath
  img=$(mktemp -u /tmp/nightos-expand-XXXXXX.img)
  toolpath="/usr/sbin:/sbin:$PATH"
  truncate -s 160M "$img" || {
    ko "espansione: impossibile creare l'immagine di prova"
    rm -f "$img"; return
  }
  if ! PATH="$toolpath" parted -s "$img" mklabel msdos \
        mkpart primary 1MiB 9MiB mkpart primary 9MiB 64MiB >/dev/null 2>&1; then
    wa "espansione: parted non disponibile, test funzionale saltato"
    rm -f "$img"; return
  fi
  before=$(usb_part_table "$img")
  # inizio e dimensione devono essere numerici: una dimensione leggibile
  # ("28,2G") farebbe fallire l'aritmetica a valle
  if printf '%s\n' "$before" | awk 'NF != 3 || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/ { bad = 1 } END { exit bad ? 1 : 0 }'; then
    ok "espansione: tabella partizioni in byte (inizio e dimensione numerici)"
  else
    ko "espansione: tabella partizioni non numerica: $(printf '%s' "$before" | head -2 | tr '\n' ' ')"
  fi
  p1=$(usb_part "$img" 1)
  p2=$(usb_part "$img" 2)
  if [ -n "$p1" ] && [ -n "$p2" ] && [ "$p1" != "$p2" ] \
     && [ "${p1##*[!0-9]}" = 1 ] && [ "${p2##*[!0-9]}" = 2 ]; then
    ok "espansione: usb_part riconosce prima e seconda partizione"
  else
    ko "espansione: usb_part restituisce '$p1' e '$p2' (attesi ...1 e ...2)"
  fi
  gap_before=$(usb_part_gap "$img" 2) || gap_before=0
  if [ "${gap_before:-0}" -gt $(( 64 * 1024 * 1024 )) ]; then
    ok "espansione: usb_part_gap misura lo spazio libero in fondo ($(( gap_before / 1024 / 1024 )) MiB)"
  else
    ko "espansione: usb_part_gap restituisce ${gap_before:-0} byte (atteso > 96 MiB)"
  fi
  rc=0
  PATH="$toolpath" usb_expand_persist "$img" >/dev/null 2>&1 || rc=$?
  gap_after=$(usb_part_gap "$img" 2) || gap_after=0
  if [ "$rc" -eq 0 ] && [ "${gap_after:-999}" -lt $(( 64 * 1024 * 1024 )) ]; then
    ok "espansione: usb_expand_persist estende la persistenza (residuo $(( gap_after / 1024 / 1024 )) MiB)"
  else
    ko "espansione: usb_expand_persist rc=$rc, residuo ${gap_after:-?} byte"
  fi
  after=$(usb_part_table "$img")
  if [ "$(printf '%s\n' "$before" | awk 'NR == 1')" = "$(printf '%s\n' "$after" | awk 'NR == 1')" ]; then
    ok "espansione: la prima partizione (sistema) non viene toccata"
  else
    ko "espansione: la prima partizione e' cambiata"
  fi
  rc=0
  PATH="$toolpath" usb_expand_persist "$img" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ] && [ "$after" = "$(usb_part_table "$img")" ]; then
    ok "espansione: idempotente (secondo giro rc=0, tabella invariata)"
  else
    ko "espansione: secondo giro rc=$rc o tabella modificata"
  fi
  # Failure path su un'immagine NUOVA (quella sopra ha gia' residuo 0 e
  # uscirebbe subito dal ramo "occupa gia' tutta la chiavetta")
  ro=$(mktemp -u /tmp/nightos-expand-ro-XXXXXX.img)
  if truncate -s 160M "$ro" 2>/dev/null \
     && PATH="$toolpath" parted -s "$ro" mklabel msdos \
          mkpart primary 1MiB 9MiB mkpart primary 9MiB 64MiB >/dev/null 2>&1; then
    chmod 400 "$ro"
    rc=0
    PATH="$toolpath" usb_expand_persist "$ro" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -ne 0 ]; then
      ok "espansione: su supporto non scrivibile il fallimento viene riportato (rc=$rc)"
    else
      ko "espansione: fallimento non riportato su immagine in sola lettura"
    fi
    chmod 600 "$ro"
  else
    ko "espansione: impossibile preparare l'immagine per il test di fallimento"
  fi
  rm -f "$img" "$ro"
}
usb_expand_test

# Scrittura adattiva: si copia solo l'area di sistema e la persistenza nasce
# alla dimensione del supporto. Il test usa file (parted, mformat, mke2fs e
# blkid lavorano anche sui file), quindi non servono privilegi ne' una USB.
usb_adaptive_test() {
  local src tgt data prefix start bcount rc toolpath
  toolpath="$PROJECT_DIR/tools/root/usr/bin:/usr/sbin:/sbin:$PATH"
  src=$(mktemp -u /tmp/nightos-adap-src-XXXXXX.img)
  tgt=$(mktemp -u /tmp/nightos-adap-tgt-XXXXXX.img)
  data=$(mktemp -u /tmp/nightos-adap-data-XXXXXX)
  printf 'contenuto di prova\n' > "$data"
  if ! truncate -s 64M "$src" 2>/dev/null \
     || ! PATH="$toolpath" parted -s "$src" mklabel msdos \
          mkpart primary 1MiB 9MiB mkpart primary 9MiB 60MiB >/dev/null 2>&1; then
    wa "scrittura adattiva: parted non disponibile, test saltato"
    rm -f "$src" "$tgt" "$data"; return
  fi
  if ! PATH="$toolpath" mformat -i "$src@@1048576" -v NIGHTOS-SYS :: >/dev/null 2>&1 \
     || ! PATH="$toolpath" mcopy -i "$src@@1048576" "$data" ::/boot.txt >/dev/null 2>&1; then
    wa "scrittura adattiva: mtools non disponibile, test saltato"
    rm -f "$src" "$tgt" "$data"; return
  fi
  prefix=$(usb_image_prefix_bytes "$src") || prefix=0
  if [ "${prefix:-0}" -eq $(( 9 * 1024 * 1024 )) ]; then
    ok "scrittura adattiva: si copia solo l'area di sistema (fine prima partizione)"
  else
    ko "scrittura adattiva: area di sistema ${prefix:-?} byte (attesi 9437184)"
  fi
  if ! truncate -s 256M "$tgt" 2>/dev/null; then
    ko "scrittura adattiva: impossibile creare il supporto di prova"
    rm -f "$src" "$tgt" "$data"; return
  fi
  rc=0
  PATH="$toolpath" usb_write_adaptive "$src" "$tgt" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    ok "scrittura adattiva: completata su supporto piu' capiente dell'immagine"
  else
    ko "scrittura adattiva: rc=$rc"
  fi
  # confronto con la stessa funzione della scrittura reale: la testina MBR
  # 440..509 (firma del disco e voci di partizione) e' esclusa perche' e'
  # quella che viene adattata al supporto
  if usb_verify_prefix "$src" "$tgt" "$prefix" >/dev/null 2>&1; then
    ok "scrittura adattiva: sistema identico byte per byte (tabella e firma escluse)"
  else
    ko "scrittura adattiva: area di sistema diversa dal file"
  fi
  if PATH="$toolpath" mdir -i "$tgt@@1048576" ::/ 2>/dev/null | grep -qE 'boot +txt'; then
    ok "scrittura adattiva: FAT di sistema leggibile col suo contenuto"
  else
    ko "scrittura adattiva: contenuto della FAT di sistema illeggibile"
  fi
  start=$(( 9 * 1024 * 1024 ))
  if [ "$(blkid -p -O "$start" -o value -s LABEL "$tgt" 2>/dev/null)" = "NIGHTOS-PERSIST" ]; then
    ok "scrittura adattiva: persistenza con etichetta NIGHTOS-PERSIST"
  else
    ko "scrittura adattiva: etichetta della persistenza assente o errata"
  fi
  # s_blocks_count_lo sta 1024 byte dopo l'inizio del filesystem (superblocco)
  bcount=$(od -An -tu4 -j $(( start + 1024 + 4 )) -N4 "$tgt" 2>/dev/null | tr -d ' ')
  if [ "${bcount:-0}" -gt 4096 ]; then
    ok "scrittura adattiva: persistenza creata alla capacita' del supporto ($(( bcount / 256 )) MiB)"
  else
    ko "scrittura adattiva: persistenza di ${bcount:-?} blocchi (attesa > 16 MiB)"
  fi
  rc=0
  PATH="$toolpath" usb_write_adaptive "$src" "$tgt" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    ok "scrittura adattiva: ripetibile (secondo giro rc=0)"
  else
    ko "scrittura adattiva: secondo giro rc=$rc"
  fi
  rm -f "$src" "$tgt" "$data"
}
# Supporto piu' piccolo dell'immagine (2-8 GiB): la tabella dell'artefatto
# dichiara la persistenza oltre la fine del disco e parted rispondeva
# "Can't have a partition outside the disk", lasciando la chiavetta senza
# persistenza (difetto visto sul loop device da 3 GiB). Qui il difetto viene
# riprodotto e poi si verifica che usb_write_adaptive adatti la tabella da sola:
# tutto su file, parted/sfdisk/mke2fs/blkid lavorano sui file, niente root.
usb_small_target_test() {
  local src tgt broken data toolpath prefix end size_bytes start bcount expect rc
  toolpath="$PROJECT_DIR/tools/root/usr/bin:/usr/sbin:/sbin:$PATH"
  src=$(mktemp -u /tmp/nightos-small-src-XXXXXX.img)
  tgt=$(mktemp -u /tmp/nightos-small-tgt-XXXXXX.img)
  broken=$(mktemp -u /tmp/nightos-small-broken-XXXXXX.img)
  data=$(mktemp -u /tmp/nightos-small-data-XXXXXX)
  printf 'contenuto di prova\n' > "$data"
  # immagine di 128 MiB con la persistenza dichiarata fino a 120 MiB
  if ! truncate -s 128M "$src" 2>/dev/null \
     || ! PATH="$toolpath" parted -s "$src" mklabel msdos \
          mkpart primary 1MiB 9MiB mkpart primary 9MiB 120MiB >/dev/null 2>&1; then
    wa "supporto piccolo: parted non disponibile, test saltato"
    rm -f "$src" "$tgt" "$broken" "$data"; return
  fi
  if ! PATH="$toolpath" mformat -i "$src@@1048576" -v NIGHTOS-SYS :: >/dev/null 2>&1 \
     || ! PATH="$toolpath" mcopy -i "$src@@1048576" "$data" ::/boot.txt >/dev/null 2>&1; then
    wa "supporto piccolo: mtools non disponibile, test saltato"
    rm -f "$src" "$tgt" "$broken" "$data"; return
  fi
  prefix=$(usb_image_prefix_bytes "$src") || prefix=0
  if ! truncate -s 80M "$tgt" 2>/dev/null || ! truncate -s 80M "$broken" 2>/dev/null; then
    ko "supporto piccolo: impossibile creare i file di prova"
    rm -f "$src" "$tgt" "$broken" "$data"; return
  fi
  # premessa del difetto: 9 MiB di tabella copiati su 80 MiB, con la voce 2 che
  # dichiara 120 MiB. parted non riesce nemmeno a leggere il disco.
  dd if="$src" of="$broken" bs=1M count=9 conv=notrunc status=none 2>/dev/null || true
  rc=0
  PATH="$toolpath" parted -s "$broken" unit s print >/dev/null 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    ok "supporto piccolo: difetto riprodotto (parted rifiuta la tabella oltre il disco)"
  else
    ko "supporto piccolo: parted accetta la tabella oltre il disco (premessa non valida)"
  fi
  rc=0
  PATH="$toolpath" usb_write_adaptive "$src" "$tgt" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    ok "supporto piccolo: scrittura adattiva completata (tabella adattata, persistenza creata)"
  else
    ko "supporto piccolo: scrittura adattiva rc=$rc (nessuna persistenza)"
  fi
  rc=0
  PATH="$toolpath" parted -s "$tgt" unit s print >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    ok "supporto piccolo: tabella valida dopo l'adattamento (parted legge il disco)"
  else
    ko "supporto piccolo: tabella ancora oltre la fine del disco (rc=$rc)"
  fi
  end=$(usb_part_table "$tgt" | awk 'NR == 2 { print $2 + $3 }')
  size_bytes=$(usb_size_bytes "$tgt")
  if [ -n "${end:-}" ] && [ "$end" -le "$size_bytes" ] \
     && [ "$end" -ge $(( size_bytes - 1024 * 1024 )) ]; then
    ok "supporto piccolo: persistenza adattata al supporto ($(( end / 1024 / 1024 )) MiB)"
  else
    ko "supporto piccolo: fine della persistenza ${end:-?} byte su ${size_bytes:-?} byte"
  fi
  if usb_verify_prefix "$src" "$tgt" "$prefix" >/dev/null 2>&1; then
    ok "supporto piccolo: sistema identico byte per byte (tabella esclusa)"
  else
    ko "supporto piccolo: area di sistema diversa dal file"
  fi
  start=$(( 9 * 1024 * 1024 ))
  if [ "$(blkid -p -O "$start" -o value -s LABEL "$tgt" 2>/dev/null)" = "NIGHTOS-PERSIST" ]; then
    ok "supporto piccolo: persistenza ext4 con etichetta NIGHTOS-PERSIST"
  else
    ko "supporto piccolo: persistenza assente o senza etichetta"
  fi
  bcount=$(od -An -tu4 -j $(( start + 1024 + 4 )) -N4 "$tgt" 2>/dev/null | tr -d ' ')
  expect=$(( (size_bytes - start) / 4096 ))
  if [ -n "${bcount:-}" ] && [ "$bcount" -gt $(( expect - 128 )) ] && [ "$bcount" -le "$expect" ]; then
    ok "supporto piccolo: filesystem dimensionato sul supporto ($(( bcount * 4 / 1024 )) MiB)"
  else
    ko "supporto piccolo: filesystem di ${bcount:-?} blocchi (attesi ~$expect)"
  fi
  rc=0
  PATH="$toolpath" usb_write_adaptive "$src" "$tgt" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ] \
     && [ "$(usb_part_table "$tgt" | awk 'NR == 2 { print $2 + $3 }')" = "$end" ]; then
    ok "supporto piccolo: ripetibile (secondo giro rc=0, tabella invariata)"
  else
    ko "supporto piccolo: secondo giro rc=$rc o tabella modificata"
  fi
  rm -f "$src" "$tgt" "$broken" "$data"
}

# Firma del disco rigenerata da parted. L'immagine NightOS ha l'identificativo
# del disco nullo (byte 440..443); quando la persistenza viene estesa parted ne
# assegna uno e sul supporto reale il confronto del contenuto falliva con 9 byte
# diversi, tutti nella testina MBR (azzerando anche la firma i due lati
# tornavano identici). Qui il caso si riproduce con parted su file (stesso comando
  # del ramo dispositivo di usb_persist_create, mentre sul ramo file la voce di
  # tabella viene riscritta direttamente) e si controlla che il confronto mascherato resti
# identico mentre quello con la vecchia maschera 446..509 no.
usb_disk_id_test() {
  local src tgt toolpath prefix rc id_src id_tgt masked_src masked_tgt
  toolpath="$PROJECT_DIR/tools/root/usr/bin:/usr/sbin:/sbin:$PATH"
  src=$(mktemp -u /tmp/nightos-diskid-src-XXXXXX.img)
  tgt=$(mktemp -u /tmp/nightos-diskid-tgt-XXXXXX.img)
  legacy_mask() {
    local p="$1" n="$2"
    { head -c 446 "$p"; head -c 64 /dev/zero; tail -c +511 "$p" | head -c $(( n - 510 )); } \
      | sha256sum | cut -d' ' -f1
  }
  if ! truncate -s 64M "$src" 2>/dev/null \
     || ! PATH="$toolpath" parted -s "$src" mklabel msdos \
          mkpart primary 1MiB 9MiB mkpart primary 9MiB 60MiB >/dev/null 2>&1; then
    wa "firma del disco: parted non disponibile, test saltato"
    rm -f "$src" "$tgt"; return
  fi
  # stato dell'immagine NightOS: identificativo del disco nullo
  printf '\0\0\0\0' | dd of="$src" bs=1 seek=440 conv=notrunc status=none 2>/dev/null
  id_src=$(od -An -tx1 -j 440 -N 4 "$src" 2>/dev/null | tr -d ' \n')
  prefix=$(usb_image_prefix_bytes "$src") || prefix=0
  if ! truncate -s 256M "$tgt" 2>/dev/null \
     || ! dd if="$src" of="$tgt" bs=1M count=9 conv=notrunc status=none 2>/dev/null; then
    ko "firma del disco: impossibile preparare il supporto di prova"
    rm -f "$src" "$tgt"; return
  fi
  # ramo dispositivo: e' parted a riscrivere la tabella (e la firma del disco)
  rc=0
  PATH="$toolpath" parted -s "$tgt" unit s resizepart 2 100% >/dev/null 2>&1 || rc=$?
  id_tgt=$(od -An -tx1 -j 440 -N 4 "$tgt" 2>/dev/null | tr -d ' \n')
  if [ "$rc" -eq 0 ] && [ "$id_src" = "00000000" ] && [ "$id_tgt" != "00000000" ]; then
    ok "firma del disco: parted ne assegna una nuova riscrivendo la tabella ($id_tgt)"
  else
    ko "firma del disco: non rigenerata (immagine ${id_src:-?}, supporto ${id_tgt:-?}, rc=$rc)"
  fi
  masked_src=$(usb_masked_sha256 "$src" "$prefix")
  masked_tgt=$(usb_masked_sha256 "$tgt" "$prefix")
  if [ -n "$masked_src" ] && [ "$masked_src" = "$masked_tgt" ]; then
    ok "firma del disco: confronto mascherato ignora firma (440..443) e voci (446..509)"
  else
    ko "firma del disco: confronto mascherato diverso dopo la riscrittura della tabella"
  fi
  if [ "$(legacy_mask "$src" "$prefix")" != "$(legacy_mask "$tgt" "$prefix")" ]; then
    ok "firma del disco: con la vecchia maschera 446..509 i due lati differiscono"
  else
    ko "firma del disco: identici anche con la vecchia maschera (caso non riprodotto)"
  fi
  if usb_verify_prefix "$src" "$tgt" "$prefix" >/dev/null 2>&1; then
    ok "firma del disco: usb_verify_prefix accetta il contenuto identico"
  else
    ko "firma del disco: usb_verify_prefix rifiuta un contenuto identico"
  fi
  rm -f "$src" "$tgt"
}
usb_adaptive_test
usb_small_target_test
usb_disk_id_test
usb_default=$(sed -n 's/^ARTIFACT="\([a-z]*\)".*/\1/p' "$PROJECT_DIR/scripts/write-usb.sh" | head -1)
if [ "$DEFAULT_USB_ARTIFACT" = image ] && [ "$usb_default" = image ]; then
  ok "artefatto USB predefinito coerente: image (persistenza preservata)"
else
  ko "artefatto USB predefinito: scrittura.sh='$DEFAULT_USB_ARTIFACT' write-usb.sh='$usb_default' (atteso image)"
fi
# Guardie in /usr/local/bin: precedono i binari Debian nel PATH e non li sostituiscono.
for f in xfce4-session-logout librewolf; do
  if [ -x "$ROOTFS/usr/local/bin/$f" ] && [ ! -L "$ROOTFS/usr/local/bin/$f" ]; then
    ok "guardia installata: /usr/local/bin/$f"
  else
    ko "guardia assente: /usr/local/bin/$f"
  fi
done
if grep -qs 'flock -n 9' "$ROOTFS/usr/local/bin/xfce4-session-logout" 2>/dev/null; then
  ok "spegnimento: una sola richiesta alla volta (flock)"
else
  ko "spegnimento: nessuna protezione dal doppio clic"
fi
if grep -qs '^sync$' "$ROOTFS/usr/local/bin/xfce4-session-logout" 2>/dev/null; then
  ko "spegnimento: sync bloccante nella guardia (il menu resta fermo finche' la USB non e' scritta)"
else
  ok "spegnimento: nessun sync bloccante (il sync lo fa systemd allo shut down)"
fi
# Il blocco della sessione non passa piu' dal greeter (che lasciava la VT della
# sessione attiva e raggiungibile con Ctrl+Alt+F7): lo esegue light-locker, che
# copre la sessione sulla stessa VT e prende la tastiera.
if dpkg-query --root="$ROOTFS" -W -f='${Status}' light-locker 2>/dev/null | grep -q 'install ok installed' && \
   [ -x "$ROOTFS/usr/bin/light-locker-command" ] && \
   [ -f "$ROOTFS/etc/xdg/autostart/light-locker.desktop" ]; then
  ok "blocco della sessione: light-locker installato e avviato con la sessione"
else
  ko "blocco della sessione: light-locker assente (nessun bloccaschermo)"
fi
if grep -qs 'name="LockCommand" type="string" value="light-locker-command --lock"' \
     "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml" 2>/dev/null; then
  ok "blocco della sessione: LockCommand esegue light-locker (menu, xflock4, tasto)"
else
  ko "blocco della sessione: LockCommand non configurato"
fi
if [ ! -e "$ROOTFS/usr/local/bin/xflock4" ]; then
  ok "blocco della sessione: nessun wrapper xflock4 (meccanismo nativo di XFCE)"
else
  ko "blocco della sessione: wrapper xflock4 residuo da una versione precedente"
fi
if grep -qs 'parentlock' "$ROOTFS/usr/local/bin/librewolf" 2>/dev/null && \
   ! grep -qs 'rm -rf.*\.librewolf' "$ROOTFS/usr/local/bin/librewolf" 2>/dev/null; then
  ok "LibreWolf: lock orfani rimossi senza toccare il profilo"
else
  ko "LibreWolf: gestione dei lock di profilo assente o distruttiva"
fi
# Il lock di serializzazione deve essere chiuso prima di exec: se resta aperto
# lo eredita il browser e ogni avvio successivo aspetta il timeout di flock
# (avvii lenti o che sembrano non partire).
if grep -qs 'exec 9>&-' "$ROOTFS/usr/local/bin/librewolf" 2>/dev/null; then
  ok "LibreWolf: lock di avvio rilasciato prima di exec (nessuna attesa al secondo avvio)"
else
  ko "LibreWolf: il lock di avvio resta aperto nel browser"
fi
if [ -x "$ROOTFS/usr/local/sbin/nightos-selftest" ]; then
  ok "nightos-selftest installato"
else
  ko "nightos-selftest assente"
fi
if grep -qs 'update_initramfs=no' "$ROOTFS/etc/initramfs-tools/update-initramfs.conf" 2>/dev/null; then
  ok "initramfs di Debian disattivato (l'initramfs e' quello di NightOS)"
else
  ko "initramfs-tools genererebbe initrd inutili nello strato scrivibile"
fi
# Un solo elenco dei componenti: si legge dalla directory installata.
if grep -qs 'BASE/components' "$ROOTFS/usr/local/sbin/nightos-update" && \
   ! grep -qsE '^COMPONENTS="nightos-' "$ROOTFS/usr/local/sbin/nightos-update"; then
  ok "nightos-update: elenco componenti derivato dalla directory"
else
  ko "nightos-update: elenco componenti duplicato nello script"
fi
if grep -qs '/run/nightos-esp' "$ROOTFS/usr/local/sbin/nightos-version" 2>/dev/null; then
  ko "nightos-version usa un percorso di stato inesistente (/run/nightos-esp)"
else
  ok "nightos-version: percorsi di stato coerenti con nightos-boot-sync"
fi
if grep -qs "quasi piena" "$PROJECT_DIR/config/initramfs/init"; then
  ok "init: avviso quando la persistenza e' quasi piena"
else
  ko "init: nessun controllo dello spazio della persistenza"
fi

hdr "Identita' NightOS (rinomina)"
legacy=$( { cd "$ROOTFS" && find . -iname '*mylinux*' -print -quit 2>/dev/null; } || true)
if [ -z "$legacy" ]; then
  ok "nessun percorso con il vecchio nome nel rootfs"
else
  ko "percorsi con il vecchio nome: $legacy"
fi
exp_cmds=$(ls "$PROJECT_DIR"/config/system/nightos-* 2>/dev/null | wc -l)
got_cmds=$(ls "$ROOTFS"/usr/local/sbin/nightos-* 2>/dev/null | wc -l)
if [ "$exp_cmds" -ge 15 ] && [ "$got_cmds" -eq "$exp_cmds" ]; then
  ok "comandi nightos-* installati ($got_cmds)"
else
  ko "comandi nightos-* attesi=$exp_cmds installati=$got_cmds"
fi
if ls "$ROOTFS"/usr/local/sbin/mylinux-* >/dev/null 2>&1; then
  ko "comandi con il vecchio prefisso ancora presenti"
else
  ok "nessun comando con il vecchio prefisso"
fi
if grep -qsx "NIGHTOS_VERSION=${NIGHTOS_VERSION}" "$ROOTFS/etc/nightos-release" && \
   grep -qs '^NAME="NightOS' "$ROOTFS/etc/nightos-release"; then
  ok "/etc/nightos-release: NightOS ${NIGHTOS_VERSION}"
else
  ko "/etc/nightos-release assente o con versione errata"
fi
if ls "$ROOTFS"/etc/systemd/system/multi-user.target.wants/mylinux-* >/dev/null 2>&1 || \
   ls "$ROOTFS"/etc/systemd/system/timers.target.wants/mylinux-* >/dev/null 2>&1; then
  ko "servizi systemd con il vecchio nome ancora abilitati"
else
  ok "nessun servizio systemd con il vecchio nome"
fi
if [ -e "$ROOTFS/etc/systemd/system/nightos-firewall.service" ] && \
   [ -e "$ROOTFS/etc/systemd/system/nightos-memory-guard.timer" ]; then
  ok "unita' systemd nightos-* presenti"
else
  ko "unita' systemd nightos-* mancanti"
fi

hdr "Permessi dei binari di sistema"
missing_bits=""
for f in /usr/bin/sudo /usr/bin/pkexec /usr/lib/dbus-1.0/dbus-daemon-launch-helper \
         /usr/bin/passwd /usr/lib/polkit-1/polkit-agent-helper-1 /usr/sbin/unix_chkpwd; do
  [ -u "$ROOTFS$f" ] || [ -g "$ROOTFS$f" ] || missing_bits="$missing_bits $f"
done
if [ -z "$missing_bits" ]; then
  ok "setuid/setgid presenti su sudo, pkexec, helper D-Bus/polkit"
else
  ko "bit di privilegio mancanti:$missing_bits"
fi
# proprietari: un rootfs estratto senza privilegi li perde tutti (uid 0) e
# lightdm non riuscirebbe a scrivere la Xauthority del greeter. Il rootfs e'
# scritto con gli id della user namespace (uid 0 = base subuid): i confronti
# vanno fatti sulla mappa, non sui nomi.
# Se verify gira come root (per esempio con sudo) i range subuid dell'utente non
# sono quelli di root: si usa il proprietario del progetto, altrimenti ogni
# confronto sui proprietari fallirebbe pur essendo corretto.
VERIFY_USER=$(id -un)
if [ "$VERIFY_USER" = root ]; then
  VERIFY_USER=$(stat -c %U "$PROJECT_DIR" 2>/dev/null || echo root)
fi
BASE_U=$(awk -F: -v u="$VERIFY_USER" '$1 == u {print $2}' /etc/subuid 2>/dev/null | head -1)
BASE_G=$(awk -F: -v u="$VERIFY_USER" '$1 == u {print $2}' /etc/subgid 2>/dev/null | head -1)
BASE_U=${BASE_U:-0}; BASE_G=${BASE_G:-0}
tree_owner() {   # $1 percorso, $2 utente, $3 gruppo
  local u g
  u=$(awk -F: -v n="$2" '$1 == n {print $3}' "$ROOTFS/etc/passwd")
  g=$(awk -F: -v n="$3" '$1 == n {print $3}' "$ROOTFS/etc/group")
  [ -n "$u" ] && [ -n "$g" ] || return 1
  [ "$(stat -c %u "$ROOTFS$1" 2>/dev/null)" = "$((BASE_U + u))" ] && \
  [ "$(stat -c %g "$ROOTFS$1" 2>/dev/null)" = "$((BASE_G + g))" ]
}
if tree_owner /var/lib/lightdm lightdm lightdm; then
  ok "/var/lib/lightdm appartiene a lightdm"
else
  ko "/var/lib/lightdm con proprietario errato ($(stat -c %u:%g "$ROOTFS/var/lib/lightdm" 2>/dev/null))"
fi
if awk -F: '$3 == 1000 { found = 1 } END { exit !found }' "$ROOTFS/etc/passwd"; then
  ko "rootfs con un utente uid 1000 precreato (l'account nasce al primo avvio)"
else
  ok "nessun utente precreato: l'account viene creato al primo avvio"
fi
if [ -x "$ROOTFS/usr/local/sbin/nightos-firstboot" ]; then
  ok "nightos-firstboot installato in /usr/local/sbin"
else
  ko "nightos-firstboot assente"
fi
hdr "Lingua e localizzazione"
if grep -qx 'LANG=en_US.UTF-8' "$ROOTFS/etc/default/locale" 2>/dev/null; then
  ok "lingua predefinita: inglese (LANG=en_US.UTF-8)"
else
  ko "lingua predefinita non inglese in /etc/default/locale"
fi
ARCHIVE="$ROOTFS/usr/lib/locale/locale-archive"
if grep -vE '^[[:space:]]*#' "$ROOTFS/etc/locale.gen" 2>/dev/null | grep -qs '^en_US.UTF-8 UTF-8$' && \
   grep -vE '^[[:space:]]*#' "$ROOTFS/etc/locale.gen" 2>/dev/null | grep -qs '^it_IT.UTF-8 UTF-8$' && \
   grep -qa 'en_US.utf8' "$ARCHIVE" 2>/dev/null && grep -qa 'it_IT.utf8' "$ARCHIVE" 2>/dev/null; then
  ok "locale generati: en_US.UTF-8 e it_IT.UTF-8 (scelta a runtime, nessuna rigenerazione)"
else
  ko "locale mancanti: la scelta della lingua non sarebbe immediata"
fi
if grep -q '^XKBLAYOUT="us"' "$ROOTFS/etc/default/keyboard" 2>/dev/null; then
  ok "tastiera predefinita coerente con l'inglese (us)"
else
  ko "tastiera predefinita non allineata alla lingua predefinita"
fi
if grep -qs 'Language / Lingua' "$ROOTFS/usr/local/sbin/nightos-firstboot" \
   && grep -qs '/var/lib/nightos/language' "$ROOTFS/usr/local/sbin/nightos-firstboot"; then
  ok "primo avvio: scelta English/Italiano salvata nella configurazione"
else
  ko "primo avvio senza scelta della lingua o senza salvataggio della scelta"
fi
if grep -qs 'Language / Lingua' "$ROOTFS/usr/local/sbin/nightos-firstboot" \
   && awk '/Language \/ Lingua/{found=1} /User name:/{if (found) exit 0; exit 1}' \
        "$ROOTFS/usr/local/sbin/nightos-firstboot" >/dev/null 2>&1; then
  ok "la lingua viene chiesta prima della creazione dell'account"
else
  ko "la scelta della lingua non precede la creazione dell'account"
fi
CAT="$ROOTFS/usr/local/lib/nightos/catalog/it.tsv"
if [ -s "$CAT" ]; then
  t=$(wc -l < "$CAT")
  [ "$t" -ge 100 ] && ok "catalogo italiano dei comandi: $t messaggi" || ko "catalogo italiano ridotto ($t messaggi)"
  if grep -qs 'persistenza' "$CAT" && grep -qs 'aggiornament' "$CAT"; then
    ok "catalogo italiano con le traduzioni attese"
  else
    ko "catalogo italiano senza le traduzioni attese"
  fi
else
  ko "catalogo italiano assente (/usr/local/lib/nightos/catalog/it.tsv)"
fi
if [ -r "$ROOTFS/usr/local/lib/nightos/i18n.sh" ]; then
  ok "libreria dei messaggi installata (/usr/local/lib/nightos/i18n.sh)"
else
  ko "libreria i18n assente"
fi
if grep -vE '^[[:space:]]*#' "$ROOTFS/usr/local/lib/nightos/i18n.sh" | grep -qs 'gettext'; then
  ko "la libreria dei messaggi dipende ancora da gettext"
else
  ok "messaggi senza dipendenze esterne (catalogo letto in bash)"
fi
n=$(grep -l 'n_ ' "$ROOTFS"/usr/local/sbin/nightos-* 2>/dev/null | wc -l)
[ "$n" -ge 10 ] && ok "comandi con messaggi traducibili: $n" || wa "comandi con messaggi traducibili: $n"

FB="$ROOTFS/etc/systemd/system/nightos-firstboot.service"
if [ -f "$FB" ] && grep -qs '^Before=.*lightdm.service' "$FB" && \
   [ -L "$ROOTFS/etc/systemd/system/multi-user.target.wants/nightos-firstboot.service" ]; then
  ok "prima configurazione prima del display manager (unita' abilitata)"
else
  ko "unita' nightos-firstboot mancante, non abilitata o non ordinata prima di lightdm"
fi
if grep -qs '^autologin-user=' "$ROOTFS"/etc/lightdm/lightdm.conf* "$ROOTFS"/etc/lightdm/lightdm.conf.d/* 2>/dev/null; then
  ko "autologin ancora configurato in lightdm"
else
  ok "nessun autologin: il greeter chiede utente e password"
fi
# il supporto e' montato ro dall'initramfs (squashfs in uso): scrivere sul /boot
# richiede di rimontare QUEL mount in scrittura, non di montarlo una seconda volta
# il supporto va montato in scrittura quando possibile: in sola lettura ogni
# secondo mount dello stesso dispositivo resta ro (kernel: write-protected)
if grep -qs 'mount -t "$MEDIUM_FS" -o rw,noatime' "$IINIT" && \
   grep -qs 'mount -t "$MEDIUM_FS" -o ro' "$IINIT"; then
  ok "supporto montato rw con fallback in sola lettura (CD, dispositivo protetto)"
else
  ko "supporto montato solo in sola lettura: gli aggiornamenti del boot falliscono"
fi

if grep -qs 'findmnt -no TARGET --source' "$ROOTFS/usr/local/sbin/nightos-boot-sync"; then
  ok "boot-sync rimonta rw il supporto gia' montato ro dall'initramfs"
else
  ko "boot-sync monta di nuovo un supporto gia' montato (dispositivo write-protected)"
fi

# il dispositivo di avvio lo scrive l'initramfs in /run/nightos: leggendolo
# da $STATE (/var/lib/nightos) il rebuild non trovava nulla e sostituiva
# l'immagine in uso, troncandola. Il controllo copre rebuild e rollback.
if ! grep -qs '\$STATE/boot-device' "$ROOTFS/usr/local/sbin/nightos-update" && \
   [ "$(grep -c '\$NIGHTOS_RUN/boot-device' "$ROOTFS/usr/local/sbin/nightos-update")" -ge 2 ]; then
  ok "rebuild/rollback leggono boot-device da /run/nightos (percorso scritto dall'init)"
else
  ko "rebuild/rollback leggono boot-device da un percorso che l'init non scrive"
fi

# Stato GPU: una sola fonte (nightos-gpu), usata anche da hw-report, in sola
# lettura e capace di distinguere il rendering software dal driver KMS.
if grep -qs 'nightos-gpu --short' "$ROOTFS/usr/local/sbin/nightos-hw-report" && \
   ! grep -qs 'moduli video' "$ROOTFS/usr/local/sbin/nightos-hw-report"; then
  ok "hw-report delega lo stato GPU a nightos-gpu (nessuna duplicazione)"
else
  ko "hw-report duplica il rilevamento GPU"
fi
if grep -qsE 'llvmpipe|softpipe|swrast' "$ROOTFS/usr/local/sbin/nightos-gpu"; then
  ok "nightos-gpu riconosce il rendering software (llvmpipe/softpipe/swrast)"
else
  ko "nightos-gpu non distingue il rendering software"
fi
if [ -x "$ROOTFS/usr/local/sbin/nightos-gpu" ] && \
   ! grep -qsE '^\s*(rm|mv|mkdir|install|tee)\s|>\s*/(etc|usr|var)/' \
       "$ROOTFS/usr/local/sbin/nightos-gpu"; then
  ok "nightos-gpu in sola lettura (non scrive file di sistema)"
else
  ko "nightos-gpu scrive o modifica il sistema"
fi

hdr "Browser predefinito (LibreWolf)"
if dpkg-query --root="$ROOTFS" -W -f='${Status}' librewolf 2>/dev/null | grep -q 'install ok installed'; then
  ok "librewolf installato ($(dpkg-query --root="$ROOTFS" -W -f='${Version}' librewolf 2>/dev/null))"
else
  ko "librewolf non installato"
fi
if dpkg-query --root="$ROOTFS" -W -f='${Status}' firefox-esr 2>/dev/null | grep -q 'install ok installed'; then
  ko "firefox-esr ancora installato: due browser configurati"
else
  ok "firefox-esr assente (un solo browser nel sistema)"
fi
# La catena di update-alternatives si legge a mano: i collegamenti sono
# assoluti (/etc/alternatives/...) e readlink -f li risolverebbe sull'host.
wwb=$(readlink "$ROOTFS/usr/bin/x-www-browser" 2>/dev/null || true)
if [ "$wwb" = "/etc/alternatives/x-www-browser" ] && \
   [ "$(readlink "$ROOTFS$wwb" 2>/dev/null || true)" = "/usr/bin/librewolf" ]; then
  ok "alternativa x-www-browser: LibreWolf"
else
  ko "alternativa x-www-browser non indirizzata a LibreWolf (${wwb:-assente})"
fi
if grep -qs '^x-scheme-handler/http=librewolf.desktop' "$ROOTFS/etc/xdg/mimeapps.list" 2>/dev/null && \
   grep -qs '^x-scheme-handler/https=librewolf.desktop' "$ROOTFS/etc/xdg/mimeapps.list" 2>/dev/null; then
  ok "associazioni di sistema: HTTP e HTTPS aperti con LibreWolf"
else
  ko "associazioni HTTP/HTTPS non indirizzate a LibreWolf"
fi
if grep -qs '^Exec=librewolf %u' "$ROOTFS/usr/local/share/applications/librewolf.desktop" 2>/dev/null; then
  ok "launcher del browser: passa dalla guardia /usr/local/bin/librewolf"
else
  ko "launcher del browser senza guardia (Exec con percorso assoluto)"
fi
if grep -qs 'librewolf.desktop' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" 2>/dev/null && \
   ! grep -qs 'firefox' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" 2>/dev/null; then
  ok "pannello: il launcher del browser e' LibreWolf"
else
  ko "pannello: launcher del browser non aggiornato a LibreWolf"
fi
# La chiave non e' nel progetto: viene scaricata in fase di build e accettata
# solo se l'impronta corrisponde (controllo qui sotto). Un file di chiave nel
# progetto sarebbe un blob binario che invecchia in silenzio.
if [ -s "$ROOTFS/etc/apt/keyrings/librewolf.gpg" ] && \
   [ ! -e "$PROJECT_DIR/config/system/apt/librewolf.gpg" ]; then
  ok "chiave del repository LibreWolf: scaricata in build, nessuna copia nel progetto"
elif [ -e "$PROJECT_DIR/config/system/apt/librewolf.gpg" ]; then
  ko "chiave del repository LibreWolf ancora committata nel progetto"
else
  ko "chiave del repository LibreWolf assente nel rootfs"
fi
if grep -qs '^URIs: https://repo.librewolf.net$' "$ROOTFS/etc/apt/sources.list.d/librewolf.sources" 2>/dev/null && \
   grep -qs '^Signed-By: /etc/apt/keyrings/librewolf.gpg$' "$ROOTFS/etc/apt/sources.list.d/librewolf.sources" 2>/dev/null; then
  ok "sorgente APT del browser firmata con la chiave del progetto"
else
  ko "sorgente APT del browser assente o non firmata"
fi
if grep -qs '^Pin-Priority: 1001$' "$ROOTFS/etc/apt/preferences.d/librewolf.pref" 2>/dev/null && \
   grep -qs '^Package: librewolf$' "$ROOTFS/etc/apt/preferences.d/librewolf.pref" 2>/dev/null; then
  ok "pin del browser limitato al solo pacchetto librewolf"
else
  ko "pin del repository del browser assente o non limitato a librewolf"
fi
if command -v gpg >/dev/null 2>&1 && \
   gpg --show-keys --with-fingerprint "$ROOTFS/etc/apt/keyrings/librewolf.gpg" 2>/dev/null \
     | tr -d ' ' | grep -qs '662E3CDD6FE329002D0CA5BB40339DD82B12EF16'; then
  ok "chiave del browser: impronta 662E3CDD...2B12EF16 (attesa)"
else
  wa "impronta della chiave del browser non verificabile"
fi

hdr "Suite office (LibreOffice)"
# Sei applicazioni, un pacchetto per componente: il meta-pacchetto "libreoffice"
# non e' usato, quindi l'elenco qui sotto e' anche la prova che c'e' tutto.
for p in libreoffice-writer libreoffice-calc libreoffice-impress \
         libreoffice-draw libreoffice-base libreoffice-math; do
  if dpkg-query --root="$ROOTFS" -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'; then
    ok "$p installato ($(dpkg-query --root="$ROOTFS" -W -f='${Version}' "$p" 2>/dev/null))"
  else
    ko "$p non installato"
  fi
done
if [ -x "$ROOTFS/usr/lib/libreoffice/program/soffice.bin" ]; then
  ok "motore della suite presente (soffice.bin)"
else
  ko "soffice.bin assente: LibreOffice non si avvia"
fi
if dpkg-query --root="$ROOTFS" -W -f='${Status}' libreoffice-gtk3 2>/dev/null | grep -q 'install ok installed'; then
  ok "backend GTK3 presente (tema, font e dialoghi di XFCE)"
else
  ko "libreoffice-gtk3 assente: integrazione grafica incompleta"
fi
# Base: Firebird embedded (C++). HSQLDB dipende da un JRE, ~200 MiB inutili qui.
if dpkg-query --root="$ROOTFS" -W -f='${Status}' libreoffice-sdbc-firebird 2>/dev/null | grep -q 'install ok installed'; then
  ok "Base: motore embedded Firebird"
else
  ko "Base senza motore embedded: impossibile creare database"
fi
java=0
for j in default-jre openjdk-21-jre-headless openjdk-21-jre libreoffice-sdbc-hsqldb; do
  dpkg-query --root="$ROOTFS" -W -f='${Status}' "$j" 2>/dev/null | grep -q 'install ok installed' \
    && java=$((java + 1))
done
if [ "$java" -eq 0 ]; then
  ok "nessun JRE installato (Base usa solo Firebird)"
else
  ko "$java pacchetti Java presenti: dipendenza non necessaria per la suite"
fi
# Lingue: l'inglese e' nativo del programma, l'italiano arriva con i suoi pacchetti.
for p in libreoffice-l10n-it libreoffice-help-it libreoffice-help-en-us hunspell-it hunspell-en-us; do
  if dpkg-query --root="$ROOTFS" -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'; then
    ok "lingue: $p installato"
  else
    ko "lingue: $p mancante"
  fi
done
if [ -s "$ROOTFS/usr/lib/libreoffice/program/resource/it/LC_MESSAGES/sw.mo" ] && \
   [ -s "$ROOTFS/usr/lib/libreoffice/program/resource/it/LC_MESSAGES/sfx.mo" ]; then
  ok "interfaccia italiana presente (Writer e shell della suite)"
else
  ko "risorse italiane dell'interfaccia assenti"
fi
if [ -s "$ROOTFS/usr/lib/libreoffice/share/registry/Langpack-it.xcd" ]; then
  ok "pacchetto di lingua italiana registrato (Langpack-it.xcd)"
else
  ko "pacchetto di lingua italiana non registrato"
fi
# Menu: i .desktop dei pacchetti Debian, visibili e avviabili.
miss=""
for a in writer calc impress draw base math; do
  f="$ROOTFS/usr/share/applications/libreoffice-$a.desktop"
  if [ -f "$f" ] && grep -qs '^Exec=' "$f" && ! grep -qs '^NoDisplay=true' "$f"; then
    :
  else
    miss="$miss libreoffice-$a"
  fi
done
if [ -z "$miss" ]; then ok "menu: le sei voci di LibreOffice sono visibili"; else ko "menu: voci assenti o nascoste:$miss"; fi
# Associazioni dei documenti: ogni formato apre l'applicazione che lo gestisce.
assoc_missing=""
while read -r mime app; do
  grep -qs "^$mime=$app$" "$ROOTFS/etc/xdg/mimeapps.list" || assoc_missing="$assoc_missing $mime"
done <<'EOF'
application/vnd.oasis.opendocument.text libreoffice-writer.desktop
application/msword libreoffice-writer.desktop
application/vnd.openxmlformats-officedocument.wordprocessingml.document libreoffice-writer.desktop
application/vnd.oasis.opendocument.spreadsheet libreoffice-calc.desktop
application/vnd.openxmlformats-officedocument.spreadsheetml.sheet libreoffice-calc.desktop
application/vnd.oasis.opendocument.presentation libreoffice-impress.desktop
application/vnd.ms-powerpoint libreoffice-impress.desktop
application/vnd.oasis.opendocument.graphics libreoffice-draw.desktop
application/pdf libreoffice-draw.desktop
application/vnd.oasis.opendocument.formula libreoffice-math.desktop
application/vnd.oasis.opendocument.database libreoffice-base.desktop
EOF
if [ -z "$assoc_missing" ]; then
  ok "associazioni dei documenti: ODF, Office e PDF alle applicazioni corrette"
else
  ko "associazioni mancanti:$assoc_missing"
fi
if ls "$ROOTFS"/etc/xdg/autostart/*libreoffice* >/dev/null 2>&1; then
  ko "LibreOffice aggiunge una voce di avvio automatico"
else
  ok "nessun avvio automatico di LibreOffice (niente processi in background)"
fi

hdr "Identita' visiva: logo (luna su viola) e nomi della distribuzione"
OSR="$ROOTFS/etc/os-release"
if [ -f "$OSR" ] && [ ! -L "$OSR" ]; then
  ok "/etc/os-release: file regolare con precedenza su /usr/lib/os-release"
else
  ko "/etc/os-release non e' un file regolare (un symlink a base-files viene sovrascritto dagli aggiornamenti)"
fi
# LC_ALL=C e nessun confronto sul testo: l'output di dpkg-divert e' tradotto,
# mentre con una diversion assente non stampa nulla.
if LC_ALL=C dpkg-divert --admindir="$ROOTFS/var/lib/dpkg" --list /etc/os-release 2>/dev/null \
     | grep -q .; then
  ok "os-release: diversion attiva (base-files non puo' riportare il branding Debian)"
else
  ko "os-release: nessuna diversion, un aggiornamento di base-files cancellerebbe il branding"
fi
if grep -qsx "PRETTY_NAME=\"NightOS ${NIGHTOS_VERSION}\"" "$OSR" 2>/dev/null && \
   grep -qs '^NAME="NightOS"' "$OSR" 2>/dev/null && \
   grep -qs '^ID_LIKE=debian' "$OSR" 2>/dev/null; then
  ok "/etc/os-release: NightOS ${NIGHTOS_VERSION} (ID_LIKE=debian per la compatibilita')"
else
  ko "/etc/os-release non dichiara NightOS"
fi
ICONS="$PROJECT_DIR/config/xfce/icons"
n_icons=0
for s in 16 22 24 32 48 64 128 256; do
  [ -f "$ICONS/nightos-logo-$s.png" ] && n_icons=$((n_icons + 1))
done
if [ "$n_icons" = 8 ]; then
  ok "icone del logo: 8 misure (16..256)"
else
  ko "icone del logo: $n_icons misure su 8"
fi
if [ -f "$ICONS/nightos-logo-48.png" ] && \
   cmp -s "$ICONS/nightos-logo-48.png" "$ROOTFS/usr/share/icons/hicolor/48x48/apps/nightos-logo.png" && \
   cmp -s "$ICONS/nightos-logo-48.png" "$ROOTFS/usr/share/icons/hicolor/48x48/apps/distributor-logo.png"; then
  ok "icone installate in hicolor e come distributor-logo (menu XFCE)"
else
  ko "icone del logo non installate o diverse da quelle di progetto"
fi
bad=0
for s in 16 22 24 32 48 64 128 256; do
  file -b "$ICONS/nightos-logo-$s.png" 2>/dev/null | grep -qs "PNG image data, $s x $s," || bad=$((bad + 1))
done
if [ "$bad" -eq 0 ]; then
  ok "icone del logo: PNG validi alle 8 misure dichiarate"
else
  ko "icone del logo: $bad file mancanti o con dimensioni incoerenti"
fi
if grep -qs 'value="distributor-logo"' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" 2>/dev/null; then
  ok "menu applicazioni: icona del pulsante = logo NightOS"
else
  ko "menu applicazioni: icona del pulsante non e' il logo NightOS"
fi
greeter_theme=$(sed -n 's/^icon-theme-name *= *//p' \
  "$ROOTFS/etc/lightdm/lightdm-gtk-greeter.conf.d/50-nightos.conf" 2>/dev/null | head -1)
if [ -n "$greeter_theme" ] && [ -d "$ROOTFS/usr/share/icons/$greeter_theme" ]; then
  ok "greeter: tema icone '$greeter_theme' presente nel sistema"
else
  ko "greeter: tema icone '${greeter_theme:-?}' assente (icone di ripiego)"
fi
n_sessions=$(grep -c 'name="sessions"' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml" 2>/dev/null || true)
if [ "${n_sessions:-0}" = 1 ] && \
   grep -qs 'name="Failsafe"' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml"; then
  ok "sessione XFCE: una sola definizione di sessions (Failsafe X11)"
else
  ko "sessione XFCE: proprieta' sessions duplicata o Failsafe assente"
fi
if grep -qsE '^(After|Wants)=systemd-udev-settle' \
     "$ROOTFS/etc/systemd/system/lightdm.service.d/50-nightos-dri.conf" 2>/dev/null; then
  ko "lightdm attende systemd-udev-settle (unita' deprecata: avvio piu' lento)"
else
  ok "lightdm senza systemd-udev-settle (solo attesa del nodo DRM)"
fi

# Identita' visiva: palette viola coerente, wallpaper riproducibile (il logo
# citava "NI  TO": mancavano i glifi G/H/S/V), greeter e menu GRUB allineati.
WALL_SRC="$PROJECT_DIR/config/xfce/wallpaper.png"
WALL_DST="$ROOTFS/usr/share/backgrounds/nightos/wallpaper.png"
if cmp -s "$WALL_SRC" "$WALL_DST"; then
  ok "wallpaper installata identica a quella di progetto"
else
  ko "wallpaper installata diversa da quella di progetto"
fi
if [ -f "$WALL_DST" ] && file -b "$WALL_DST" 2>/dev/null | grep -qs '1920 x 1080'; then
  ok "wallpaper 1920x1080"
else
  ko "wallpaper assente o con dimensioni inattese"
fi
wsz=$(stat -c %s "$WALL_SRC" 2>/dev/null || echo 0)
if [ "$wsz" -gt 100000 ]; then
  ok "wallpaper PNG completa ($(( wsz / 1024 )) KiB)"
else
  ko "wallpaper PNG sospetta: $(( wsz / 1024 )) KiB"
fi
XFCE_XML="$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml"
if grep -qs 'value="0.055"' "$XFCE_XML/xfce4-desktop.xml" 2>/dev/null && \
   grep -qs 'value="0.133"' "$XFCE_XML/xfce4-panel.xml" 2>/dev/null; then
  ok "tinta viola allineata fra desktop e pannello"
else
  ko "desktop e pannello senza la palette viola"
fi
if grep -qs '^background = /usr/share/backgrounds/nightos/wallpaper.png' \
   "$ROOTFS/etc/lightdm/lightdm-gtk-greeter.conf.d/50-nightos.conf" 2>/dev/null; then
  ok "greeter con la wallpaper NightOS"
else
  ko "greeter senza la wallpaper NightOS"
fi
if grep -qs 'color_highlight=white/magenta' "$ROOTFS/usr/share/nightos/grub.cfg" 2>/dev/null; then
  ok "menu GRUB con la voce selezionata lilla"
else
  ko "menu GRUB senza colori dell'identita'"
fi
# Il menu grafico UEFI richiede il font: senza loadfont gfxterm lascia lo
# schermo nero e il menu si vede solo sulla seriale.
for cfg in grub.cfg grub-iso.cfg; do
  if grep -qs 'loadfont /boot/grub/fonts/unicode.pf2' "$PROJECT_DIR/config/grub/$cfg" && \
     grep -qs 'color_normal=light-gray/black' "$PROJECT_DIR/config/grub/$cfg"; then
    ok "$cfg: font caricato e colori dell'identita'"
  else
    ko "$cfg: senza loadfont o senza colori (menu nero o predefinito)"
  fi
done
if grep -qs 'unicode.pf2' "$PROJECT_DIR/scripts/mk-iso.sh" && \
   grep -qs 'unicode.pf2' "$PROJECT_DIR/scripts/mk-image.sh"; then
  ok "font unicode incluso dalla ISO e dall'immagine"
else
  ko "font unicode non incluso in ISO o immagine"
fi

# il file e' 0440 di root (obbligatorio per sudo): si controllano permessi e
# proprietario qui, la policy nel generatore (il contenuto non e' leggibile senza
# privilegi), e il funzionamento reale nello scenario firstboot.
SUDOERS="$ROOTFS/etc/sudoers.d/90-nightos"
if [ "$(stat -c %a "$SUDOERS" 2>/dev/null)" = "440" ] && \
   [ "$(stat -c %u "$SUDOERS" 2>/dev/null)" = "$BASE_U" ]; then
  ok "sudoers.d/90-nightos 0440 di root"
else
  ko "sudoers.d/90-nightos con permessi o proprietario errati"
fi
if grep -qs '^%sudo ALL=(ALL:ALL) NOPASSWD: ALL' "$PROJECT_DIR/scripts/configure-rootfs.sh" && \
   ! grep -qsE '^nightos ALL=' "$PROJECT_DIR/scripts/configure-rootfs.sh"; then
  ok "policy sudo per gruppo %sudo (non legata al nome dell'utente)"
else
  ko "policy sudo legata a un nome utente fisso"
fi
if ! awk -F: '$1 == "nopasswdlogin" && $4 != "" { found = 1 } END { exit !found }' \
     "$ROOTFS/etc/group"; then
  ok "nessun account nel gruppo nopasswdlogin (login senza password)"
else
  ko "account con login senza password (gruppo nopasswdlogin)"
fi
if grep -qs 'chpasswd' "$ROOTFS/usr/local/sbin/nightos-firstboot" && \
   ! grep -qsE 'useradd .*(-p|--password)' "$ROOTFS/usr/local/sbin/nightos-firstboot"; then
  ok "password passata a chpasswd da stdin (mai in argv o nei log)"
else
  ko "password sulla riga di comando in nightos-firstboot"
fi
if [ -f "$ROOTFS/etc/sudoers" ] && [ "$(stat -c %a "$ROOTFS/etc/sudoers")" = "440" ]; then
  ok "/etc/sudoers 0440"
else
  ko "/etc/sudoers con permessi errati"
fi

hdr "Riepilogo"
printf '  PASS=%d  FAIL=%d  WARN=%d\n' "$PASS" "$FAIL" "$WARN"
} 2>&1 | tee "$REPORT"

echo
echo "report salvato in $REPORT"
# conta solo le righe di esito, non il riepilogo "PASS=x FAIL=y".
# Le righe del report contengono i codici colore di ko(): vanno tolti, altrimenti
# la ricerca di "^  FAIL" non trova nulla e la suite usciva 0 con dei FAIL.
FAILN=$(sed 's/\x1b\[[0-9;]*m//g' "$REPORT" | grep -c '^  FAIL' || true)
if [ "${FAILN:-0}" -eq 0 ]; then exit 0; else exit 1; fi
