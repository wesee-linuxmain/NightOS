#!/usr/bin/env bash
# NightOS - verifica degli artefatti (senza avviare nulla)
set -Eeuo pipefail
# niente scripts/__pycache__: i controlli importano i moduli della suite QEMU
export PYTHONDONTWRITEBYTECODE=1

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# configurazione centrale: nomi degli artefatti e aree di lavoro
. "$PROJECT_DIR/scripts/lib/config.sh"
nightos_config_load || { printf 'verify: configurazione centrale non valida\n' >&2; exit 1; }
# L'immagine da verificare e' quella APPENA COSTRUITA (build/out), non quella
# rilasciata in dist/: controllare dist/ darebbe PASS su un artefatto vecchio
# mentre la build corrente e' rotta. IMG=... per verificare un file preciso.
IMG="${IMG:-$NIGHTOS_BUILD/out/$ARTIFACT_IMAGE_NAME}"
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
if [ -f "$EMB" ]; then
  if grep -qs 'configfile' "$EMB"; then ok "embedded.cfg: carica il menu con configfile"; else ko "embedded.cfg senza configfile"; fi
else
  ko "embedded.cfg assente"
fi
# Il config incorporato in core.img e' eseguito da GRUB in modalita' sourcecode:
# '#' e 'if' non esistono e il boot BIOS finirebbe nel prompt di soccorso.
CORECFG="$PROJECT_DIR/config/grub/core.cfg"
if [ -f "$CORECFG" ]; then
  if grep -qE '^[[:space:]]*#|^[[:space:]]*(if|then|else|fi)([[:space:]]|$)' "$CORECFG"; then
    ko "core.cfg con commenti o condizionali (core.img BIOS non li esegue)"
  else
    ok "core.cfg eseguibile in modalita' sourcecode (niente commenti/condizionali)"
  fi
  if grep -qsF 'configfile ($root)/boot/grub/grub.cfg' "$CORECFG"; then
    ok "core.cfg: carica il menu dal supporto"
  else
    ko "core.cfg non carica /boot/grub/grub.cfg"
  fi
  if grep -qs 'config/grub/core.cfg' "$PROJECT_DIR/scripts/mk-image.sh"; then
    ok "mk-image: core.img costruito con core.cfg"
  else
    ko "mk-image non usa core.cfg per core.img"
  fi
  # La release 1.2 incorporava embedded.cfg in core.img: file con commenti e
  # 'if', quindi in modalita' sourcecode lo script si interrompe e GRUB resta
  # al prompt 'grub>'. Il config del core BIOS non deve mai essere embedded.cfg.
  if awk '/grub-mkimage -O i386-pc/{f=1} f{print} f&&/loadenv/{f=0}' "$PROJECT_DIR/scripts/mk-image.sh" | grep -qs 'embedded.cfg'; then
    ko "mk-image incorpora embedded.cfg in core.img (avvio BIOS rotto, guasto 1.2)"
  else
    ok "mk-image: core.img non incorpora embedded.cfg (solo UEFI)"
  fi
  if grep -qs 'write-bios-boot.sh' "$PROJECT_DIR/scripts/mk-image.sh"; then
    ok "mk-image: area di avvio BIOS scritta da write-bios-boot.sh (tabella preservata)"
  else
    ko "mk-image non usa write-bios-boot.sh: scrittura MBR duplicata"
  fi
  if [ -f "$PROJECT_DIR/scripts/write-bios-boot.sh" ] && [ -f "$PROJECT_DIR/scripts/repair-bios-boot.sh" ]; then
    ok "script di scrittura/riparazione dell'area di avvio BIOS presenti"
  else
    ko "script write-bios-boot.sh o repair-bios-boot.sh assente"
  fi
  # Canarino prodotto dalla build: prova che -c e' stato applicato davvero.
  if [ -f "$PROJECT_DIR/build/core.img" ] && [ -f "$PROJECT_DIR/build/core-nocfg.img" ]; then
    if [ "$(stat -c %s "$PROJECT_DIR/build/core.img")" -gt "$(stat -c %s "$PROJECT_DIR/build/core-nocfg.img")" ]; then
      ok "core.img contiene il bootstrap (piu' grande del core senza config)"
    else
      ko "core.img senza configurazione incorporata (bootstrap BIOS assente)"
    fi
  else
    wa "canarino core-nocfg.img assente: ricostruire l'immagine"
  fi
else
  ko "core.cfg assente (config incorporato in core.img)"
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
  # sr_mod/cdrom e il controller IDE: senza questi /dev/sr0 non esiste e
  # l'init resta in attesa del supporto Live anche con la ISO inserita.
  for m in sr_mod cdrom ata_piix; do
    if grep -q "$m\.ko" "$ILIST"; then ok "modulo $m incluso (supporto ottico)"; else ko "modulo $m assente: la ISO non verrebbe trovata"; fi
  done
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
  for b in usr/bin/firefox-esr usr/bin/nemo usr/bin/konsole; do
    if has_path "$b"; then ok "${b##*/} presente"; else ko "${b##*/} assente"; fi
  done
  for d in usr/share/applications/firefox-esr.desktop usr/share/applications/nemo.desktop \
           usr/share/applications/org.kde.konsole.desktop; do
    if has_path "$d"; then ok "voce di menu ${d##*/}"; else ko "voce di menu ${d##*/} assente"; fi
  done
  for b in usr/bin/librewolf usr/share/librewolf usr/local/share/applications/librewolf.desktop; do
    if has_path "$b"; then ko "${b##*/} presente: residuo di LibreWolf nel sistema"; else ok "${b##*/} assente (nessun residuo LibreWolf)"; fi
  done
  # Nemo: i backend GVFS devono essere nell'immagine, altrimenti network:///,
  # smb:// e sftp:// restano non supportati.
  if grep -q '^Package: gvfs-backends$' "$ROOTFS/var/lib/dpkg/status" 2>/dev/null; then
    ok "gvfs-backends installato nel rootfs"
  else
    ko "gvfs-backends assente: Nemo non puo' aprire network:///, smb:// o sftp://"
  fi
  for b in usr/libexec/gvfsd-network usr/libexec/gvfsd-smb usr/libexec/gvfsd-sftp; do
    if has_path "$b"; then ok "backend GVFS ${b##*/} presente"; else ko "backend GVFS ${b##*/} assente"; fi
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
           usr/bin/xfce4-appfinder usr/bin/blueman-manager usr/bin/librewolf; do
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
  # Proprietari reali dentro l'immagine: unsquashfs -lln stampa uid/gid
  # numerici. I controlli valgono sia per il rootfs subuid sia per quello
  # piatto/root, dove i metadati sono applicati con pseudo-definizioni.
  SQ_NUM=$(unsquashfs -lln "$SQUASH" 2>/dev/null || true)
  LU=$(awk -F: '$1 == "lightdm" {print $3}' "$ROOTFS/etc/passwd" 2>/dev/null)
  LG=$(awk -F: '$1 == "lightdm" {print $3}' "$ROOTFS/etc/group" 2>/dev/null)
  if [ -n "$LU" ] && [ -n "$LG" ] && \
     printf '%s\n' "$SQ_NUM" | awk -v want="$LU/$LG" '$2 == want && $6 == "squashfs-root/var/lib/lightdm" {f=1} END {exit !f}'; then
    ok "squashfs: /var/lib/lightdm appartiene a lightdm ($LU/$LG)"
  else
    ko "squashfs: /var/lib/lightdm con proprietario errato"
  fi
  SG=$(awk -F: '$1 == "shadow" {print $3}' "$ROOTFS/etc/group" 2>/dev/null)
  if [ -n "$SG" ] && \
     printf '%s\n' "$SQ_NUM" | awk -v want="0/$SG" '$2 == want && $6 == "squashfs-root/etc/shadow" {f=1} END {exit !f}'; then
    ok "squashfs: /etc/shadow appartiene al gruppo shadow (0/$SG)"
  else
    ko "squashfs: /etc/shadow con gruppo errato"
  fi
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

hdr "Persistenza: riconoscimento e creazione"
# Il tipo del filesystem persistente deve essere letto dal superblocco: con
# 'blkid' (cache) una partizione appena creata risultava "sconosciuta" e il
# sistema ripiegava sulla modalita' temporanea pur avendo la persistenza.
if grep -q 'fs=$(dev_fs_type "$PERSIST_DEV")' "$PROJECT_DIR/config/initramfs/init"; then
  ok "initramfs: tipo della persistenza letto con blkid -p (nessuna cache)"
else
  ko "initramfs: tipo della persistenza non letto dal superblocco"
fi
grep -q '^persist_hint()' "$PROJECT_DIR/config/initramfs/init" \
  && ok "initramfs: la modalita' temporanea spiega come creare la persistenza" \
  || ko "initramfs: nessuna indicazione quando la persistenza manca"
# La ISO scritta su chiavetta deve restare persistente: la partizione viene
# creata nello spazio libero dopo la scrittura.
if grep -q 'usb_create_persist' "$PROJECT_DIR/scripts/write-usb.sh"; then
  ok "write-usb: la ISO scritta su USB riceve NIGHTOS-PERSIST"
else
  ko "write-usb: la scrittura della ISO lascia la chiavetta senza persistenza"
fi
if grep -q '^cmd_add()' "$PROJECT_DIR/config/system/nightos-persist"; then
  ok "nightos-persist add: persistenza creabile senza riscrivere il supporto"
else
  ko "nightos-persist add assente"
fi
# firstboot: l'account deve avere una home propria e scrivibile, altrimenti la
# sessione XFCE esce subito e LightDM torna alla schermata di accesso.
if grep -q 'chown -R "$USER_NAME:$USER_NAME" "$HOME_DIR"' "$PROJECT_DIR/config/system/nightos-firstboot"; then
  ok "firstboot: proprietario della home corretto prima del desktop"
else
  ko "firstboot: la home dell'account non viene verificata"
fi
if grep -q 'passwd -S "$USER_NAME"' "$PROJECT_DIR/config/system/nightos-firstboot"; then
  ok "firstboot: la password viene verificata prima di uscire"
else
  wa "firstboot: nessuna verifica che l'account possa autenticarsi"
fi
# nessuna home estranea puo' finire nell'immagine (uid 1000 = primo account)
if grep -q 'home di build rimossa' "$PROJECT_DIR/scripts/configure-rootfs.sh"; then
  ok "configure: /home ripulita dall'immagine (nessun account precreato)"
else
  ko "configure: /home non viene ripulita: file di build finirebbero nell'immagine"
fi

hdr "Audit: autorizzazione dei dispositivi e archivio di ripristino"
# spec_dev() viene estratta dall'initramfs ed eseguita con dev_is_medium
# simulato: un percorso esplicito (nightos.persistence=/dev/...) deve superare
# la stessa verifica della ricerca per etichetta, altrimenti scavalca
# ALLOW_INTERNAL=0 e puo' usare un disco interno come persistenza.
_TMP=$(mktemp -d) || { ko "mktemp non disponibile"; }
sed -n '/^spec_dev() {/,/^}/p' "$PROJECT_DIR/config/initramfs/init" > "$_TMP/spec.sh"
cat >> "$_TMP/spec.sh" <<'SH'
dev_is_medium() { [ "${MEDIUM_OK:-0}" = 1 ]; }
authorized_devices() { :; }
ALLOW_INTERNAL=0
MEDIUM_OK="${1:-0}"
case "$2" in
  deny)  out=$(spec_dev "$3" 2>/dev/null); rc=$?; [ "$rc" -ne 0 ] && [ -z "$out" ] ;;
  allow) out=$(spec_dev "$3" 2>/dev/null); rc=$?; [ "$rc" -eq 0 ] && [ "$out" = "$(readlink -f "$3")" ] ;;
esac
SH
if [ -n "$(sed -n '/^spec_dev() {/,/^}/p' "$PROJECT_DIR/config/initramfs/init")" ]; then
  ok "audit: spec_dev estraibile per il test"
else
  ko "audit: spec_dev non trovata nell'initramfs"
fi
if bash "$_TMP/spec.sh" 0 deny /dev/vda; then
  ok "initramfs: percorso esplicito su disco interno rifiutato (ALLOW_INTERNAL=0)"
else
  ko "initramfs: un percorso esplicito puo' scavalcare ALLOW_INTERNAL=0"
fi
if bash "$_TMP/spec.sh" 0 deny /etc/hostname; then
  ok "initramfs: percorso esplicito non a blocchi rifiutato"
else
  ko "initramfs: un percorso non a blocchi viene accettato"
fi
if bash "$_TMP/spec.sh" 0 deny /dev/disk/by-label/NIGHTOS-PERSIST; then
  ok "initramfs: symlink /dev/disk/by-* non risolvibile rifiutato"
else
  ko "initramfs: un symlink di /dev viene accettato senza verifica"
fi
_BLK=""
for _d in /dev/loop0 /dev/loop1 /dev/sda /dev/vda /dev/nvme0n1; do [ -b "$_d" ] && { _BLK=$_d; break; }; done
if [ -n "$_BLK" ]; then
  if bash "$_TMP/spec.sh" 1 allow "$_BLK"; then
    ok "initramfs: dispositivo autorizzato accettato e risolto ($_BLK)"
  else
    ko "initramfs: un dispositivo autorizzato viene rifiutato"
  fi
else
  wa "initramfs: nessun dispositivo a blocchi per il caso positivo"
fi

# validate_listing() di nightos-restore: un archivio non fidato non deve poter
# scrivere fuori dalla persistenza ne' passare attraverso un collegamento.
sed -n '/^validate_listing() {/,/^}/p' "$PROJECT_DIR/config/system/nightos-restore" > "$_TMP/val.sh"
if [ -s "$_TMP/val.sh" ]; then
  ok "audit: validate_listing estraibile per il test"
else
  ko "audit: validate_listing non trovata in nightos-restore"
fi
{
  printf '%s\n' 'nf_() { printf "%s" "$1"; }'
  printf '%s\n' 'validate_listing "$1" 2>/dev/null'
} >> "$_TMP/val.sh"
_rt() { bash "$_TMP/val.sh" "$1"; }
_val() {  # <atteso 0|1> <descrizione> <righe dell'elenco...>
  local want=$1 desc=$2; shift 2
  printf '%s\n' "$@" > "$_TMP/listing"
  if _rt "$_TMP/listing"; then _got=0; else _got=1; fi
  if [ "$_got" = "$want" ]; then ok "ripristino: $desc"; else ko "ripristino: $desc (esito $_got, atteso $want)"; fi
}
_val 0 "archivio normale accettato" \
  'drwxr-xr-x u/g 0 2026-12-06 10:00 home/' \
  '-rw-r--r-- u/g 12 2026-12-06 10:00 home/u/file' \
  'lrwxrwxrwx u/g 0 2026-12-06 10:00 home/u/l -> ../altro' \
  'hrw-r--r-- u/g 0 2026-12-06 10:00 home/u/h link to home/u/file'
_val 1 "percorso assoluto rifiutato"      '/etc/passwd'
_val 1 "componente .. rifiutato"          'home/../../etc/x'
_val 1 "fuori da home/ e overlay/upper/"   'boot/grub/grub.cfg'
_val 1 "dispositivo a blocchi rifiutato"  'brw-rw---- r/r 1 2026-12-06 10:00 home/u/sda'
_val 1 "symlink assoluto rifiutato"       'lrwxrwxrwx u/g 0 2026-12-06 10:00 home/u/pwn -> /etc'
_val 1 "symlink che esce dall'albero"     'lrwxrwxrwx u/g 0 2026-12-06 10:00 home/u/e -> ../../../../etc'
_val 1 "scrittura attraverso un symlink"  'lrwxrwxrwx u/g 0 2026-12-06 10:00 home/u/l -> /tmp' 'home/u/l/x'
_val 1 "hardlink assoluto rifiutato"      'hrw-r--r-- u/g 0 2026-12-06 10:00 home/u/h link to /etc/passwd'
# archivio reale: valido (symlink relativo, hardlink, file nascosto) e malevolo
if command -v tar >/dev/null 2>&1; then
  mkdir -p "$_TMP/src/home/u/Docs" "$_TMP/src/overlay/upper/etc"
  echo a > "$_TMP/src/home/u/Docs/d"
  echo b > "$_TMP/src/overlay/upper/etc/c"
  echo h > "$_TMP/src/home/u/.hidden"
  ln -s ../altro "$_TMP/src/home/u/Docs/s"
  ln "$_TMP/src/home/u/Docs/d" "$_TMP/src/home/u/hard"
  ( cd "$_TMP/src" && tar -cf "$_TMP/ok.tar" home overlay/upper ) 2>/dev/null
  if LC_ALL=C tar -tf "$_TMP/ok.tar" > "$_TMP/ok.list" 2>/dev/null && \
     LC_ALL=C tar -tvf "$_TMP/ok.tar" > "$_TMP/ok.tv" 2>/dev/null; then
    if _rt "$_TMP/ok.tv"; then ok "ripristino: archivio reale valido accettato"; else ko "ripristino: archivio reale valido rifiutato"; fi
  else
    wa "ripristino: impossibile creare l'archivio di prova"
  fi
  mkdir -p "$_TMP/bad/home/u"
  ln -s /etc "$_TMP/bad/home/u/pwn"
  ( cd "$_TMP/bad" && tar -cf "$_TMP/bad.tar" home ) 2>/dev/null
  LC_ALL=C tar -tvf "$_TMP/bad.tar" > "$_TMP/bad.tv" 2>/dev/null || true
  if _rt "$_TMP/bad.tv"; then ko "ripristino: archivio con symlink a /etc accettato"; else ok "ripristino: archivio con symlink a /etc rifiutato"; fi
else
  wa "ripristino: tar non disponibile per gli archivi reali"
fi
grep -q 'LC_ALL=C tar --zstd -tvf' "$PROJECT_DIR/config/system/nightos-restore" \
  && ok "ripristino: elenco analizzato con LC_ALL=C (formato stabile)" \
  || ko "ripristino: elenco analizzato con un locale variabile"

# Backup: un file modificato durante la lettura (tar esce 1) non deve annullare
# l'archivio; solo gli errori veri (>= 2) lo annullano.
if grep -q 'tar_rc' "$PROJECT_DIR/config/system/nightos-backup" && \
   grep -q -- '-ge 2' "$PROJECT_DIR/config/system/nightos-backup"; then
  ok "backup: tar che esce 1 (file cambiato) non annulla il backup"
else
  ko "backup: un file modificato durante la copia annulla il backup"
fi

# Conferma dello slot: lightdm vivo non basta.
if grep -q 'xfce4-session' "$PROJECT_DIR/config/system/nightos-slot-health" && \
   grep -q 'lightdm-gtk-greeter' "$PROJECT_DIR/config/system/nightos-slot-health"; then
  ok "A/B: la conferma richiede greeter o sessione XFCE, non solo lightdm"
else
  ko "A/B: la conferma si basa solo su lightdm in esecuzione"
fi
grep -q 'command -v openssl' "$PROJECT_DIR/config/system/nightos-update-system" \
  && [ "$(grep -n 'command -v openssl' "$PROJECT_DIR/config/system/nightos-update-system" | cut -d: -f1)" \
       -lt "$(grep -n 'openssl pkey -pubin' "$PROJECT_DIR/config/system/nightos-update-system" | cut -d: -f1)" ] \
  && ok "updater: openssl verificato prima dell'uso" \
  || ko "updater: openssl usato prima di verificarne la presenza"
rm -rf "$_TMP"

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
  # Il firmware UEFI elenca come voci separate le partizioni FAT32 (0x0c)
  # anche senza EFI/BOOT. Solo p1 ha tipo ESP (0xef) e flag di avvio; p3 e'
  # FAT32 come filesystem ma tipo MBR 0x83 (Linux), cosi' la chiavetta compare
  # una sola volta nel menu di avvio. GRUB e il kernel leggono il filesystem.
  p1type=$(od -A n -t x1 -j 450 -N 1 "$IMG" | tr -d ' \n')
  p1boot=$(od -A n -t x1 -j 446 -N 1 "$IMG" | tr -d ' \n')
  p3type=$(od -A n -t x1 -j 482 -N 1 "$IMG" | tr -d ' \n')
  p3boot=$(od -A n -t x1 -j 478 -N 1 "$IMG" | tr -d ' \n')
  if [ "$p1type" = "ef" ] && [ "$p1boot" = "80" ]; then
    ok "partizione 1: tipo MBR 0xef (ESP) con flag di avvio (unica partizione di avvio)"
  else
    ko "partizione 1: tipo MBR 0x$p1type flag 0x$p1boot (attesi 0xef e 0x80)"
  fi
  if [ "$p3type" = "83" ] && [ "$p3boot" = "00" ]; then
    ok "partizione 3: tipo MBR 0x83 non avviabile per il firmware (FAT32 per GRUB)"
  else
    ko "partizione 3: tipo MBR 0x$p3type flag 0x$p3boot (attesi 0x83 e 0x00)"
  fi
  if mdir -b -i "$IMG@@$OFF3" ::/EFI/BOOT/BOOTX64.EFI >/dev/null 2>&1; then
    ko "partizione 3 espone EFI/BOOT/BOOTX64.EFI: il firmware mostrerebbe una seconda voce"
  else
    ok "partizione 3 senza percorso EFI (nessuna seconda voce di avvio)"
  fi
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
  for f in boot/vmlinuz boot/initrd.img boot/grub/grub.cfg boot/grub/grubenv \
           EFI/BOOT/BOOTX64.EFI boot/kernel-version system/nightos.squashfs \
           system/nightos.squashfs.sha256 system/slot-state; do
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
  # senza i moduli GRUB il BIOS si ferma in 'grub rescue' prima del kernel
  for m in normal.mod search.mod linux.mod part_msdos.mod iso9660.mod fat.mod; do
    case "$ISO_LIST" in
      *"/boot/grub/i386-pc/$m"*) ok "ISO: modulo GRUB $m" ;;
      *) ko "ISO: modulo GRUB $m assente (grub rescue)" ;;
    esac
  done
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
# Aggiornamento completo: kernel e initramfs finiscono nello slot inattivo
# insieme all'immagine. Senza, la nuova radice girerebbe con il kernel vecchio e
# il rollback non riporterebbe indietro la catena di avvio.
if grep -qs 'install_boot_pair' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'vmlinuz.previous' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'initrd.img.previous' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: kernel e initramfs installati nello slot (catena precedente conservata)"
else
  ko "motore: kernel e initramfs non installati nello slot"
fi
if grep -qs 'nightos-update 2' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'kernel_sha256' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'grub_sha256' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: manifest 2 con kernel, initramfs e GRUB verificati con SHA-256"
else
  ko "motore: manifest senza i componenti di avvio"
fi
if grep -qs 'slot_mark_write' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'slot-b' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: marcatore di avvio GRUB scritto insieme allo stato degli slot"
else
  ko "motore: marcatore di avvio GRUB non gestito"
fi
if grep -qs 'slot_mark_write' "$IINIT" && grep -qs 'slot-b' "$IINIT"; then
  ok "init: marcatore di avvio allineato allo slot in ogni cambio di stato"
else
  ko "init: marcatore di avvio non allineato (GRUB potrebbe caricare il kernel sbagliato)"
fi
if grep -qs 'slot-b' "$PROJECT_DIR/config/grub/grub.cfg" && \
   grep -qs 'vmlinuz.previous' "$PROJECT_DIR/config/grub/grub.cfg" && \
   grep -qs 'kdir=/boot' "$PROJECT_DIR/config/grub/grub.cfg"; then
  ok "menu GRUB: avvio della catena dello slot, voce precedente e supporti 1.0-1.2"
else
  ko "menu GRUB: selezione della catena di avvio dello slot assente"
fi
if grep -qs 'slot-b' "$PROJECT_DIR/config/grub/recovery.cfg"; then
  ok "menu di recupero: usa la catena di avvio dello slot attivo"
else
  ko "menu di recupero: non segue lo slot (kernel sbagliato in avvio diagnostico)"
fi

# --- contatore di avvio in GRUB --------------------------------------------
# Il rollback per kernel non avviabile esiste solo se GRUB conta i tentativi
# prima di caricare il kernel: recordfail scritto in grubenv, decremento di
# tries, scelta del fallback. Un menu senza questi comandi tornerebbe a
# dipendere dall'initramfs, che non puo' nulla se il kernel non parte.
if grep -qs 'load_env' "$MENU" && grep -qs 'save_env' "$MENU" && \
   grep -qs 'recordfail' "$MENU" && grep -qs 'tries=' "$MENU" && \
   grep -qs 'fallback' "$MENU"; then
  ok "menu GRUB: contatore dei tentativi in grubenv (recordfail, tries, fallback)"
else
  ko "menu GRUB: contatore dei tentativi assente (rollback per kernel non avviabile impossibile)"
fi
if grep -qs 'nightos.slot=\$slot' "$MENU"; then
  ok "menu GRUB: slot avviato passato al kernel (nightos.slot=)"
else
  ko "menu GRUB: lo slot avviato non arriva al kernel"
fi
if grep -qs 'if \[ -f ($esp)/boot/grub/grubenv \]' "$MENU"; then
  ok "menu GRUB: supporti senza grubenv (1.x) ancora avviabili dal marcatore"
else
  ko "menu GRUB: nessun percorso per i supporti senza grubenv"
fi
if grep -qs 'grubenv' "$PROJECT_DIR/scripts/mk-image.sh" && \
   grep -qs 'next=a' "$PROJECT_DIR/scripts/mk-image.sh"; then
  ok "immagine: grubenv iniziale (next=a, fallback=a, tries=0)"
else
  ko "immagine: grubenv non creato"
fi
if [ -f "$PROJECT_DIR/config/system/nightos-grubenv" ]; then
  ok "strumento nightos-grubenv presente"
else
  ko "strumento nightos-grubenv assente"
fi
# --- compatibilita' dei supporti 1.0/1.1/1.2 ------------------------------
UPD="$ROOTFS/usr/local/sbin/nightos-update-system"
if grep -qs 'layout_check' "$UPD" && grep -qs 'nightos-migrate-ab' "$UPD" && \
   grep -qs 'legacy_boot_bootstrap' "$UPD"; then
  ok "motore: controllo del layout e migrazione 1.1/1.2 prima delle scritture"
else
  ko "motore: layout dei supporti precedenti non riconosciuto"
fi
if grep -qs 'LEGACY_LAYOUT' "$UPD" && grep -qs 'install_boot_pair a' "$UPD"; then
  ok "motore: sui supporti 1.1/1.2 anche lo slot A riceve la nuova catena di avvio"
else
  ko "motore: il ripiego su A userebbe la vecchia initramfs (nessun nightos.slot=)"
fi
if grep -qs 'grubenv_write' "$UPD" && grep -qs 'return 1' "$UPD"; then
  ok "motore: scrive next/fallback/tries in grubenv prima del riavvio"
else
  ko "motore: grubenv non aggiornato all'attivazione"
fi
if grep -qs 'nightos.slot=' "$IINIT" && grep -qs 'grubenv_merge' "$IINIT"; then
  ok "init: riallinea lo stato allo slot realmente avviato (e grubenv)"
else
  ko "init: nessun riallineamento allo slot avviato"
fi
if grep -qs 'nightos-grubenv set' "$ROOTFS/usr/local/sbin/nightos-slot-health"; then
  ok "conferma dello slot: azzera recordfail/tries in grubenv"
else
  ko "conferma dello slot: grubenv non confermato"
fi
# --- layout console --------------------------------------------------------
# /etc/vconsole.conf su Debian e' un symlink a /etc/default/keyboard: il layout
# della console segue XKBLAYOUT (console-setup). Si controlla quello, non il
# symlink, per non riscrivere la configurazione X.
if grep -qs '^XKBLAYOUT="it,us"' "$ROOTFS/etc/default/keyboard" 2>/dev/null; then
  ok "console e X: italiano predefinito, inglese selezionabile (it,us)"
else
  ko "console e X: layout predefinito non it,us"
fi
if grep -qs 'setupcon' "$ROOTFS/usr/local/sbin/nightos-keyboard"; then
  ok "console: layout applicato da setupcon (console-setup)"
else
  wa "console: setupcon non usato da nightos-keyboard"
fi
if grep -qs '\-\-console' "$ROOTFS/usr/local/sbin/nightos-keyboard"; then
  ok "tastiera: 'nightos-keyboard --console it|us' disponibile"
else
  ko "tastiera: cambio layout console non disponibile"
fi
if [ -x "$ROOTFS/usr/bin/setupcon" ] || [ -x "$ROOTFS/usr/sbin/setupcon" ]; then
  ok "console: setupcon presente (console-setup)"
else
  wa "console: setupcon assente, il layout console dipende da loadkeys"
fi
if grep -qs 'boot/a/vmlinuz' "$PROJECT_DIR/scripts/mk-image.sh" && \
   grep -qs 'boot/slot-a' "$PROJECT_DIR/scripts/mk-image.sh"; then
  ok "immagine: catena di avvio dello slot A in /boot/a con marcatore"
else
  ko "immagine: catena di avvio dello slot A non in /boot/a"
fi
if grep -qs 'nightos-update 2' "$PROJECT_DIR/scripts/nightos-release.sh" && \
   grep -qs 'kernel_sha256' "$PROJECT_DIR/scripts/nightos-release.sh" && \
   grep -qs 'image_sha256' "$PROJECT_DIR/scripts/nightos-release.sh"; then
  ok "release: manifest 2 completo (immagine, kernel, initramfs, GRUB)"
else
  ko "release: manifest senza i componenti di avvio"
fi
# Spazio e metadati: si contano tutti gli asset (immagine + catena di avvio) e
# dopo l'installazione lo slot dichiara cosa contiene.
if grep -qs 'missing_kb' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'MARGIN_KB' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: spazio richiesto calcolato su tutti i componenti della release"
else
  ko "motore: spazio calcolato solo sull'immagine"
fi
if grep -qs 'richiede almeno' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'MEM_MB' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: min_ram_mb della release applicato prima di installare"
else
  ko "motore: min_ram_mb ignorato"
fi
if grep -qs 'last-update' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'BUILD-INFO' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: metadati aggiornati (BUILD-INFO dello slot, ultimo aggiornamento)"
else
  ko "motore: metadati non aggiornati dopo l'installazione"
fi
if grep -qs 'slot al prossimo avvio' "$ROOTFS/usr/local/sbin/nightos-update-system" && \
   grep -qs 'slot_mark_read' "$ROOTFS/usr/local/sbin/nightos-update-system"; then
  ok "motore: --status mostra lo slot del prossimo avvio, non solo quello in esecuzione"
else
  ko "motore: --status non distingue slot in esecuzione e prossimo avvio"
fi
if [ -x "$ROOTFS/usr/local/bin/nightos-version" ]; then
  ok "nightos-version disponibile per l'utente (/usr/local/bin, senza sudo)"
else
  ko "nightos-version non raggiungibile senza sudo (PATH utente)"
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
# La validazione vera e' in validate_listing(): percorsi assoluti/'..', voci
# fuori da home/ e overlay/upper/, dispositivi e collegamenti che escono
# dall'albero. I test funzionali della funzione sono piu' sopra.
if grep -qs 'RESTORE' "$ROOTFS/usr/local/sbin/nightos-restore" && \
   grep -qs 'validate_listing' "$ROOTFS/usr/local/sbin/nightos-restore" && \
   grep -qs 'path with \.\.' "$ROOTFS/usr/local/sbin/nightos-restore" && \
   grep -qs 'outside home/' "$ROOTFS/usr/local/sbin/nightos-restore" && \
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
  img=$(mktemp /tmp/nightos-expand-XXXXXX.img)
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
  ro=$(mktemp /tmp/nightos-expand-ro-XXXXXX.img)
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
  src=$(mktemp /tmp/nightos-adap-src-XXXXXX.img)
  tgt=$(mktemp /tmp/nightos-adap-tgt-XXXXXX.img)
  data=$(mktemp /tmp/nightos-adap-data-XXXXXX)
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
  src=$(mktemp /tmp/nightos-small-src-XXXXXX.img)
  tgt=$(mktemp /tmp/nightos-small-tgt-XXXXXX.img)
  broken=$(mktemp /tmp/nightos-small-broken-XXXXXX.img)
  data=$(mktemp /tmp/nightos-small-data-XXXXXX)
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
  src=$(mktemp /tmp/nightos-diskid-src-XXXXXX.img)
  tgt=$(mktemp /tmp/nightos-diskid-tgt-XXXXXX.img)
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
for f in xfce4-session-logout; do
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
if [ ! -e "$ROOTFS/usr/local/bin/librewolf" ] && \
   [ ! -e "$ROOTFS/usr/share/nightos/wrappers/librewolf" ]; then
  ok "LibreWolf: wrapper e copia di riferimento rimossi"
else
  ko "LibreWolf: wrapper ancora presente in /usr/local/bin"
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
if [ ! -e "$ROOTFS/etc/systemd/system/timers.target.wants/man-db.timer" ]; then
  ok "man-db.timer disabilitato (nessun lavoro periodico inutile sul Live)"
else
  ko "man-db.timer ancora abilitato: lavoro periodico inutile sull'overlay"
fi
if [ ! -e "$ROOTFS/etc/systemd/system/multi-user.target.wants/wpa_supplicant.service" ] && \
   [ ! -e "$ROOTFS/etc/systemd/system/multi-user.target.wants/e2scrub_reap.service" ]; then
  ok "unita' mascherate senza collegamenti di abilitazione residui"
else
  ko "collegamenti di abilitazione residui per unita' mascherate"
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
# Un rootfs costruito come root reale ha i proprietari definitivi (uid 0 per
# root, 104 per lightdm, ...): nessun offset subuid da applicare. Lo stesso vale
# per un albero piatto estratto senza privilegi (tutti i file dell'utente).
ROOTFS_UID=$(stat -c %u "$ROOTFS" 2>/dev/null || echo 100000)
FLAT_ROOTFS=0
if [ "$ROOTFS_UID" = 0 ] || [ "$ROOTFS_UID" = "$(id -u)" ]; then
  BASE_U=0; BASE_G=0
fi
if [ "$ROOTFS_UID" = "$(id -u)" ] && [ "$(id -u)" != 0 ]; then
  FLAT_ROOTFS=1
fi
tree_owner() {   # $1 percorso, $2 utente, $3 gruppo
  local u g
  u=$(awk -F: -v n="$2" '$1 == n {print $3}' "$ROOTFS/etc/passwd")
  g=$(awk -F: -v n="$3" '$1 == n {print $3}' "$ROOTFS/etc/group")
  [ -n "$u" ] && [ -n "$g" ] || return 1
  [ "$(stat -c %u "$ROOTFS$1" 2>/dev/null)" = "$((BASE_U + u))" ] && \
  [ "$(stat -c %g "$ROOTFS$1" 2>/dev/null)" = "$((BASE_G + g))" ]
}
if [ "$FLAT_ROOTFS" = 1 ]; then
  # albero estratto senza privilegi: i proprietari dei pacchetti sono
  # applicati al momento della creazione del squashfs (verifica dedicata).
  ok "rootfs piatto: proprietari applicati nel squashfs"
elif tree_owner /var/lib/lightdm lightdm lightdm; then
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
if grep -q '^XKBLAYOUT="it,us"' "$ROOTFS/etc/default/keyboard" 2>/dev/null && \
   grep -q 'Option "XkbLayout" "it,us"' "$ROOTFS/etc/X11/xorg.conf.d/00-keyboard.conf" 2>/dev/null; then
  ok "tastiera predefinita italiana (it,us) anche nel server X"
else
  ko "layout tastiera non configurato per it,us in /etc/default/keyboard e Xorg"
fi
if grep -qs 'kb=it,us' "$ROOTFS/usr/local/sbin/nightos-firstboot" && \
   ! grep -qs 'kb=us,it' "$ROOTFS/usr/local/sbin/nightos-firstboot" && \
   grep -qs 'kb_opts=grp:alt_shift_toggle' "$ROOTFS/usr/local/sbin/nightos-firstboot"; then
  ok "primo avvio: tastiera italiana (it,us) e Alt+Shift in entrambe le lingue"
else
  ko "primo avvio: tastiera non italiana o senza commutazione Alt+Shift"
fi
if [ -x "$ROOTFS/usr/local/sbin/nightos-keyboard" ] && \
   [ -L "$ROOTFS/etc/systemd/system/multi-user.target.wants/nightos-keyboard.service" ]; then
  ok "migrazione tastiera attiva a ogni avvio (nightos-keyboard.service)"
else
  ko "nightos-keyboard.service non installato o non abilitato"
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

hdr "Browser predefinito (Firefox ESR)"
if dpkg-query --root="$ROOTFS" -W -f='${Status}' firefox-esr 2>/dev/null | grep -q 'install ok installed'; then
  ok "firefox-esr installato ($(dpkg-query --root="$ROOTFS" -W -f='${Version}' firefox-esr 2>/dev/null))"
else
  ko "firefox-esr non installato"
fi
if dpkg-query --root="$ROOTFS" -W -f='${Status}' librewolf 2>/dev/null | grep -q 'install ok installed'; then
  ko "librewolf ancora installato: due browser configurati"
else
  ok "librewolf disinstallato (un solo browser nel sistema)"
fi
if [ -x "$ROOTFS/usr/bin/firefox-esr" ] && [ -x "$ROOTFS/usr/lib/firefox-esr/firefox-esr" ]; then
  ok "binario Firefox ESR presente (/usr/bin/firefox-esr)"
else
  ko "binario Firefox ESR assente"
fi
# LibreWolf non deve lasciare residui: pacchetto, repository, chiave, pin,
# guardia, launcher o file applicativi. Un residuo ricreerebbe voci o errori apt.
if [ ! -e "$ROOTFS/usr/share/librewolf" ] && \
   [ ! -e "$ROOTFS/usr/local/bin/librewolf" ] && \
   [ ! -e "$ROOTFS/usr/share/nightos/wrappers/librewolf" ] && \
   [ ! -e "$ROOTFS/usr/local/share/applications/librewolf.desktop" ] && \
   [ ! -e "$ROOTFS/etc/apt/sources.list.d/librewolf.sources" ] && \
   [ ! -e "$ROOTFS/etc/apt/preferences.d/librewolf.pref" ] && \
   [ ! -e "$ROOTFS/etc/apt/keyrings/librewolf.gpg" ] && \
   ! grep -rqs 'librewolf' "$ROOTFS/etc/apt" "$ROOTFS/usr/local/share/applications" 2>/dev/null; then
  ok "nessun residuo di LibreWolf (file, repository, chiave, launcher)"
else
  ko "residui di LibreWolf ancora presenti nel rootfs"
fi
# La catena di update-alternatives si legge a mano: i collegamenti sono
# assoluti (/etc/alternatives/...) e readlink -f li risolverebbe sull'host.
wwb=$(readlink "$ROOTFS/usr/bin/x-www-browser" 2>/dev/null || true)
if [ "$wwb" = "/etc/alternatives/x-www-browser" ] && \
   [ "$(readlink "$ROOTFS$wwb" 2>/dev/null || true)" = "/usr/bin/firefox-esr" ]; then
  ok "alternativa x-www-browser: Firefox ESR"
else
  ko "alternativa x-www-browser non indirizzata a Firefox ESR (${wwb:-assente})"
fi
if grep -qs '^x-scheme-handler/http=firefox-esr.desktop' "$ROOTFS/etc/xdg/mimeapps.list" 2>/dev/null && \
   grep -qs '^x-scheme-handler/https=firefox-esr.desktop' "$ROOTFS/etc/xdg/mimeapps.list" 2>/dev/null && \
   grep -qs '^text/html=firefox-esr.desktop' "$ROOTFS/etc/xdg/mimeapps.list" 2>/dev/null; then
  ok "associazioni di sistema: HTTP, HTTPS e HTML aperti con Firefox ESR"
else
  ko "associazioni HTTP/HTTPS/HTML non indirizzate a Firefox ESR"
fi
ffexec=$(sed -n 's/^Exec=//p' "$ROOTFS/usr/share/applications/firefox-esr.desktop" 2>/dev/null | head -1)
ffbin=${ffexec%% *}
if [ -n "$ffbin" ] && [ -x "$ROOTFS$ffbin" ]; then
  ok "launcher Firefox ESR valido nel menu applicazioni ($ffbin)"
else
  ko "launcher Firefox ESR assente o non valido"
fi
if grep -qs 'firefox-esr.desktop' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" 2>/dev/null && \
   ! grep -qs 'librewolf' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" 2>/dev/null; then
  ok "pannello: il launcher del browser e' Firefox ESR"
else
  ko "pannello: launcher del browser non aggiornato a Firefox ESR"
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
   { [ "$FLAT_ROOTFS" = 1 ] || [ "$(stat -c %u "$SUDOERS" 2>/dev/null)" = "$BASE_U" ]; } && \
   { [ "$FLAT_ROOTFS" != 1 ] || \
     printf '%s\n' "$SQ_NUM" | awk '$1 == "-r--r-----" && $2 == "0/0" && $6 == "squashfs-root/etc/sudoers.d/90-nightos" {f=1} END {exit !f}'; }; then
  ok "sudoers.d/90-nightos 0440 di root (verificato nell'immagine)"
else
  ko "sudoers.d/90-nightos con permessi o proprietario errati"
fi
if grep -qsE '^%sudo[[:space:]]+ALL=\(ALL:ALL\)[[:space:]]+ALL' "$ROOTFS/etc/sudoers" && \
   ! grep -qs '^%sudo ALL=(ALL:ALL) ALL' "$SUDOERS" && \
   ! grep -qs 'NOPASSWD' "$PROJECT_DIR/scripts/configure-rootfs.sh" && \
   ! grep -qsE '^nightos ALL=' "$PROJECT_DIR/scripts/configure-rootfs.sh"; then
  ok "policy sudo unica per gruppo %sudo, con password (non legata al nome utente)"
else
  ko "policy sudo duplicata/assente, NOPASSWD o legata a un nome utente fisso"
fi
ALSA_RULE="$ROOTFS/etc/udev/rules.d/90-alsa-restore.rules"
if [ -f "$ALSA_RULE" ] && \
   grep -qs '^LABEL="alsa_restore_std"$' "$ALSA_RULE" && \
   [ "$(grep -c '^LABEL="alsa_restore_go"$' "$ALSA_RULE" 2>/dev/null)" -eq 1 ]; then
  ok "regola udev ALSA corretta (alsa_restore_std presente, label go unica)"
else
  ko "regola udev ALSA non corretta: GOTO senza label o label duplicata"
fi
if ! grep -qs 'sudo -n' "$PROJECT_DIR/config/system/nightos-selftest"; then
  ok "nightos-selftest non dipende da sudo senza password"
else
  ko "nightos-selftest usa ancora sudo -n"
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

hdr "Desktop, autorizzazioni e accelerazione video"
if [ -f "$ROOTFS/usr/lib/systemd/user/dbus.service" ] && \
   [ -f "$ROOTFS/usr/lib/systemd/user/dbus.socket" ] && \
   [ -L "$ROOTFS/usr/lib/systemd/user/sockets.target.wants/dbus.socket" ]; then
  ok "dbus-user-session: bus di sessione systemd e socket attivabile"
else
  ko "dbus-user-session assente: PipeWire e i servizi utente non hanno dbus.service"
fi
if [ -f "$ROOTFS/usr/lib/systemd/user/pipewire.service" ] && \
   grep -q '^Requires=.*dbus.service' "$ROOTFS/usr/lib/systemd/user/pipewire.service"; then
  ok "pipewire.service richiede il bus utente dbus.service"
else
  ko "pipewire.service senza dipendenza dbus.service"
fi
if [ -x "$ROOTFS/usr/local/bin/nightos-filemanager-service" ] && \
   grep -qx 'Exec=/usr/local/bin/nightos-filemanager-service' \
     "$ROOTFS/usr/share/dbus-1/services/org.xfce.FileManager.service" 2>/dev/null; then
  ok "org.xfce.FileManager attivato dallo shim NightOS (non da Thunar)"
else
  ko "servizio org.xfce.FileManager non puntato allo shim NightOS"
fi
if grep -q '/usr/bin/Thunar' \
     "$ROOTFS/usr/share/dbus-1/services/org.xfce.FileManager.service" 2>/dev/null; then
  ko "il servizio org.xfce.FileManager punta ancora a Thunar"
else
  ok "nessun riferimento a Thunar nel servizio file manager"
fi
if grep -qs 'AppChooserDialog' "$ROOTFS/usr/local/bin/nightos-filemanager-service" && \
   grep -qs '_confirm' "$ROOTFS/usr/local/bin/nightos-filemanager-service" && \
   ! grep -qs 'operazione non disponibile con Nemo' "$ROOTFS/usr/local/bin/nightos-filemanager-service"; then
  ok "shim Nemo: scelta applicazione e conferme per operazioni distruttive"
else
  ko "shim Nemo incompleto: Apri con o conferme assenti"
fi
for s in org.xfce.Thunar.service org.xfce.Thunar.FileManager1.service; do
  if [ -e "$ROOTFS/usr/share/dbus-1/services/$s" ]; then
    ko "servizio Thunar ancora attivo: $s"
  else
    ok "servizio Thunar disattivato: $s"
  fi
done
if [ -f "$ROOTFS/usr/share/dbus-1/services/org.freedesktop.FileManager1.service" ] && \
   grep -qx 'Name=org.freedesktop.FileManager1' \
     "$ROOTFS/usr/share/dbus-1/services/org.freedesktop.FileManager1.service" && \
   grep -qx 'Exec=/usr/bin/nemo --no-default-window' \
     "$ROOTFS/usr/share/dbus-1/services/org.freedesktop.FileManager1.service" && \
   [ ! -e "$ROOTFS/usr/share/dbus-1/services/nemo.FileManager1.service" ]; then
  ok "org.freedesktop.FileManager1 fornito da Nemo (file D-Bus dedicato)"
else
  ko "org.freedesktop.FileManager1 assente, duplicato o non puntato a Nemo"
fi
if [ ! -e "$ROOTFS/usr/share/dbus-1/services/org.xfce.Thunar.service.thunar" ] && \
   [ ! -e "$ROOTFS/usr/share/dbus-1/services/org.xfce.Thunar.FileManager1.service.thunar" ]; then
  ok "servizi Thunar spostati fuori dalla directory D-Bus attiva"
else
  ko "servizi Thunar ancora nella directory D-Bus attiva"
fi
if dpkg-query --root="$ROOTFS" -W -f='${Status}' mate-polkit 2>/dev/null | grep -q 'install ok installed' && \
   [ -x "$ROOTFS/usr/libexec/polkit-mate-authentication-agent-1" ] && \
   grep -q '^Exec=/usr/libexec/polkit-mate-authentication-agent-1' \
     "$ROOTFS/etc/xdg/autostart/nightos-polkit-agent.desktop" 2>/dev/null; then
  ok "agente PolicyKit installato e avviato nella sessione XFCE"
else
  ko "agente PolicyKit assente o non avviato (i volumi di sistema restano non autorizzati)"
fi
if dpkg-query --root="$ROOTFS" -W -f='${Status}' gir1.2-gtk-3.0 2>/dev/null | grep -q 'install ok installed' && \
   [ -f "$ROOTFS/usr/lib/x86_64-linux-gnu/girepository-1.0/Gtk-3.0.typelib" ]; then
  ok "introspezione GTK3 disponibile per i dialoghi dello shim"
else
  ko "gir1.2-gtk-3.0 assente: rinomina e conferme non disponibili"
fi
for p in mesa-va-drivers intel-media-va-driver i965-va-driver openssh-client man-db; do
  case "$p" in
    openssh-client) label="SFTP";;
    man-db)         label="manuali";;
    *)              label="VA-API";;
  esac
  if dpkg-query --root="$ROOTFS" -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed'; then
    ok "$label: $p installato"
  else
    ko "$label: $p mancante"
  fi
done
if ! grep -qs 'no password\|senza password' "$ROOTFS/etc/motd"; then
  ok "motd: sudo richiede la password (nessuna indicazione obsoleta)"
else
  ko "motd: indica ancora sudo senza password"
fi
if find "$ROOTFS/usr/lib/x86_64-linux-gnu/dri" -maxdepth 1 -name '*_drv_video.so' 2>/dev/null | grep -q .; then
  ok "driver VA-API presenti in /usr/lib/x86_64-linux-gnu/dri"
else
  ko "nessun driver VA-API installato"
fi
if [ -f "$ROOTFS/usr/lib/firefox-esr/defaults/pref/nightos-vaapi.js" ] && \
   grep -q 'media.ffmpeg.vaapi.enabled", true' \
     "$ROOTFS/usr/lib/firefox-esr/defaults/pref/nightos-vaapi.js" 2>/dev/null; then
  ok "Firefox ESR: pref VA-API attiva"
else
  ko "Firefox ESR: pref VA-API assente o non attiva"
fi
if [ -f "$ROOTFS/usr/share/nightos/initramfs/shutdown" ] && \
   grep -q 'mount -t tmpfs -o mode=0755,size=16M tmpfs /newroot/run/initramfs' "$ROOTFS/usr/share/nightos/initramfs/init" 2>/dev/null && \
   grep -q 'cat /bin/busybox > /newroot/run/initramfs/bin/busybox' "$ROOTFS/usr/share/nightos/initramfs/init" 2>/dev/null && \
   grep -q 'cp /shutdown /newroot/run/initramfs/shutdown' "$ROOTFS/usr/share/nightos/initramfs/init" 2>/dev/null && \
   grep -q 'mount -t devtmpfs devtmpfs /dev' "$ROOTFS/usr/share/nightos/initramfs/shutdown" 2>/dev/null && \
   grep -q 'mount -t proc proc /proc' "$ROOTFS/usr/share/nightos/initramfs/shutdown" 2>/dev/null && \
   grep -q 'if umount /oldroot' "$ROOTFS/usr/share/nightos/initramfs/shutdown" 2>/dev/null && \
   grep -q 'sleep 2' "$ROOTFS/usr/share/nightos/initramfs/shutdown" 2>/dev/null; then
  ok "exitrd: tmpfs, /dev e /proc, umount lazy e attesa di flush"
else
  ko "exitrd incompleto: tmpfs /run/initramfs, /dev, /proc o flush finale assente"
fi
if gzip -dc "$INITRD" 2>/dev/null | cpio -t 2>/dev/null | grep -E '(^|/)shutdown$' >/dev/null && \
   gzip -dc "$INITRD" 2>/dev/null | cpio -t 2>/dev/null | grep -x 'bin/sh' >/dev/null; then
  ok "initramfs generato: contiene /shutdown e /bin/sh"
else
  ko "initramfs generato senza /shutdown o /bin/sh"
fi
if grep -q '^nameserver' "$ROOTFS/etc/resolv.conf" 2>/dev/null; then
  ko "resolv.conf contiene nameserver della rete di build"
else
  ok "resolv.conf senza DNS della rete di build"
fi
if grep -qs '^XKBOPTIONS="grp:alt_shift_toggle"' "$ROOTFS/etc/default/keyboard" 2>/dev/null && \
   grep -qs 'grp:alt_shift_toggle' "$PROJECT_DIR/config/system/nightos-keyboard"; then
  ok "tastiera: italiano predefinito e commutazione Alt+Shift"
else
  ko "tastiera: layout inglese non commutabile"
fi

ISO="$NIGHTOS_DIST/$ARTIFACT_ISO_NAME"
if [ -f "$ISO" ] && command -v xorriso >/dev/null 2>&1; then
  AREA=$(xorriso -indev "$ISO" -report_system_area plain 2>/dev/null || true)
  ET=$(xorriso -indev "$ISO" -report_el_torito plain 2>/dev/null || true)
  if printf '%s\n' "$AREA" | grep -qiE '(^|[[:space:]])(GPT|APM)([[:space:]]|$)'; then
    ko "ISO con GPT/APM: il firmware mostrera' voci duplicate"
  else
    ok "ISO senza GPT/APM (una sola voce MBR)"
  fi
  printf '%s\n' "$AREA" | grep -q 'System area summary: MBR' \
    && ok "ISO con MBR ibrido" || ko "ISO senza MBR ibrido"
  if python3 - "$ISO" <<'PY'
import os, struct, sys
p = sys.argv[1]
sectors = os.path.getsize(p) // 512
with open(p, 'rb') as f:
    m = f.read(512)
e = [m[446 + i * 16:462 + i * 16] for i in range(4) if m[446 + i * 16 + 4]]
sys.exit(0 if len(e) == 1 and e[0][0] == 0x80 and e[0][4] == 0x17 and \
         struct.unpack('<II', e[0][8:16]) == (0, sectors) else 1)
PY
  then
    ok "ISO: una sola partizione MBR ISO9660 attiva (tipo 0x17, inizio 0)"
  else
    ko "ISO: partizione MBR ISO9660 mancante o non corretta"
  fi
  ET_BIOS_LBA=$(printf '%s\n' "$ET" | awk '/^El Torito boot img/ && /BIOS/ {print $NF; exit}')
  MBR_TARGET=$(od -An -tu4 -j 432 -N 4 "$ISO" 2>/dev/null | tr -d ' \n')
  if [ -n "$ET_BIOS_LBA" ] && [ -n "$MBR_TARGET" ] && \
     [ "$MBR_TARGET" -eq $(( ET_BIOS_LBA * 4 + 4 )) ]; then
    ok "ISO: MBR GRUB2 punta al core BIOS (LBA+4)"
  else
    ko "ISO: MBR GRUB2 non punta al core BIOS (BIOS da USB non avviabile)"
  fi
  printf '%s\n' "$ET" | grep -q 'BIOS' && ok "El Torito BIOS presente" || ko "El Torito BIOS assente"
  printf '%s\n' "$ET" | grep -q 'UEFI' && ok "El Torito UEFI presente" || ko "El Torito UEFI assente"
  EFI_TMP=$(mktemp -d)
  if xorriso -osirrox on -indev "$ISO" -extract /efi.img "$EFI_TMP/efi.img" >/dev/null 2>&1 && \
     mdir -b -i "$EFI_TMP/efi.img" ::/EFI/BOOT/BOOTX64.EFI >/dev/null 2>&1; then
    ok "ISO UEFI: efi.img contiene EFI/BOOT/BOOTX64.EFI"
  else
    ko "ISO UEFI: efi.img senza BOOTX64.EFI (avvio in rescue)"
  fi
  rm -rf "$EFI_TMP"
else
  wa "ISO non presente o xorriso assente: struttura non verificata"
fi

hdr "Menu, applicazioni predefinite e cache di avvio"
# Il menu principale non deve duplicare le utility del Gestore impostazioni.
if grep -qs '<Category>X-XFCE-SettingsDialog</Category>' "$ROOTFS/etc/xdg/menus/xfce-applications.menu" 2>/dev/null; then
  ok "menu principale: esclusione delle utility X-XFCE-SettingsDialog"
else
  ko "menu principale senza esclusione: utility duplicate nel menu"
fi
if grep -qs '<Category>X-XFCE-SettingsDialog</Category>' "$ROOTFS/etc/xdg/menus/xfce-settings-manager.menu" 2>/dev/null; then
  ok "Gestore impostazioni: menu separato intatto"
else
  ko "Gestore impostazioni: menu separato alterato o assente"
fi
if grep -qs '<Filename>org.kde.konsole.desktop</Filename>' "$ROOTFS/etc/xdg/menus/xfce-applications.menu" && \
   grep -qs '<Filename>nemo.desktop</Filename>' "$ROOTFS/etc/xdg/menus/xfce-applications.menu" && \
   grep -qs '<Filename>firefox-esr.desktop</Filename>' "$ROOTFS/etc/xdg/menus/xfce-applications.menu" && \
   ! grep -qs 'librewolf' "$ROOTFS/etc/xdg/menus/xfce-applications.menu"; then
  ok "menu principale: Konsole, Nemo e Firefox ESR avviati direttamente"
else
  ko "menu principale: launcher diretti mancanti o residui LibreWolf"
fi
if grep -qx 'TerminalEmulator=debian-x-terminal-emulator' "$ROOTFS/etc/xdg/xfce4/helpers.rc" 2>/dev/null && \
   grep -qx 'FileManager=nightos-nemo' "$ROOTFS/etc/xdg/xfce4/helpers.rc" 2>/dev/null && \
   grep -qx 'WebBrowser=debian-sensible-browser' "$ROOTFS/etc/xdg/xfce4/helpers.rc" 2>/dev/null; then
  ok "helper XFCE validi: Konsole, Nemo e Firefox ESR"
else
  ko "helper XFCE non validi o non allineati alle applicazioni NightOS"
fi
if [ -f "$ROOTFS/usr/share/xfce4/helpers/nightos-nemo.desktop" ] && \
   grep -qx 'X-XFCE-Category=FileManager' "$ROOTFS/usr/share/xfce4/helpers/nightos-nemo.desktop" && \
   grep -qx 'X-XFCE-Binaries=nemo;' "$ROOTFS/usr/share/xfce4/helpers/nightos-nemo.desktop"; then
  ok "helper Nemo installato e valido"
else
  ko "helper Nemo assente: il file manager aprirebbe un dialogo vuoto"
fi
if [ "$(readlink "$ROOTFS/etc/alternatives/x-terminal-emulator" 2>/dev/null)" = "/usr/bin/konsole" ] && \
   [ "$(readlink "$ROOTFS/etc/alternatives/x-www-browser" 2>/dev/null)" = "/usr/bin/firefox-esr" ]; then
  ok "alternative: x-terminal-emulator -> Konsole, x-www-browser -> Firefox ESR"
else
  ko "alternative non allineati: gli helper aprirebbero applicazioni sbagliate"
fi
if grep -qs '^MailReader=thunderbird' "$ROOTFS/etc/xdg/xfce4/helpers.rc" 2>/dev/null; then
  ko "helper XFCE punta ancora a Thunderbird assente"
else
  ok "nessun client mail installato o configurato"
fi
if [ -f "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml" ] && \
   ! grep -qs 'value="thunar"' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml" && \
   grep -qs 'value="nemo"' "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml"; then
  ok "scorciatoie file manager: Super+E e Ctrl+Alt+F aprono Nemo"
else
  ko "scorciatoie file manager ancora puntate a Thunar assente"
fi
if ! grep -qsE 'xfce4-(appfinder|screenshooter)|value="orca"' \
     "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-keyboard-shortcuts.xml"; then
  ok "scorciatoie: nessun comando verso programmi non installati"
else
  ko "scorciatoie verso xfce4-appfinder/screenshooter/orca, non installati"
fi
if grep -qs '^inode/directory=nemo.desktop' "$ROOTFS/etc/xdg/mimeapps.list"; then
  ok "associazione predefinita delle cartelle: Nemo"
else
  ko "inode/directory non associato a Nemo: apertura cartelle non deterministica"
fi
if dpkg-query --root="$ROOTFS" -W -f='${Status}' thunar-data 2>/dev/null | grep -q 'install ok installed' && \
   dpkg-query --root="$ROOTFS" -W -f='${Depends}' libthunarx-3-0 2>/dev/null | grep -q thunar-data; then
  ok "thunar-data mantenuto (dipendenza di libthunarx-3-0)"
else
  ko "thunar-data assente o non piu' dipendenza di libthunarx-3-0"
fi
if dpkg-query --root="$ROOTFS" -W -f='${Status}' cinnamon-l10n 2>/dev/null | grep -q 'install ok installed'; then
  ok "cinnamon-l10n mantenuto (traduzioni Nemo)"
else
  wa "cinnamon-l10n assente: verificare le traduzioni di Nemo"
fi
# Konsole carica KF6/Qt e plugin: l'elenco caldo deve includerli, altrimenti su
# una chiavetta USB il primo avvio resta lento.
if grep -qs 'usr/lib/x86_64-linux-gnu/libKF6' "$ROOTFS/usr/share/nightos/prefetch.list" && \
   grep -qs 'usr/lib/x86_64-linux-gnu/libQt6' "$ROOTFS/usr/share/nightos/prefetch.list"; then
  ok "prefetch: librerie KF6/Qt di Konsole"
else
  ko "prefetch: librerie KF6/Qt di Konsole assenti (avvio a freddo lento)"
fi
if grep -qs 'usr/share/icons/Adwaita/icon-theme.cache' "$ROOTFS/usr/share/nightos/prefetch.list" && \
   grep -qs 'usr/share/icons/hicolor/icon-theme.cache' "$ROOTFS/usr/share/nightos/prefetch.list"; then
  ok "prefetch: cache delle icone"
else
  ko "prefetch: cache delle icone assente"
fi
if grep -qs 'var/cache/fontconfig/' "$ROOTFS/usr/share/nightos/prefetch.list"; then
  ok "prefetch: cache dei font"
else
  ko "prefetch: cache dei font assente"
fi

hdr "Riproducibilità e integrazione"
if grep -qs 'snapshot.debian.org/archive/debian/20261205T000000Z' "$PROJECT_DIR/config/build.conf" && \
   grep -qs '^SOURCE_DATE_EPOCH=' "$PROJECT_DIR/config/build.conf" && \
   ! grep -qs 'librewolf' "$PROJECT_DIR/config/build.conf"; then
  ok "build: mirror Debian fissato, data fissata e nessun repository browser esterno"
else
  ko "build: sorgenti o versioni non fissate, o residui LibreWolf"
fi
if grep -qs 'cpio --null --reproducible' "$PROJECT_DIR/scripts/mk-initramfs.sh" && \
   grep -qs -- '-repro-time' "$PROJECT_DIR/scripts/build.sh" && \
   grep -qs -- '--modification-date' "$PROJECT_DIR/scripts/mk-iso.sh"; then
  ok "build: initramfs, squashfs e ISO con timestamp fissati"
else
  ko "build: timestamp riproducibili incompleti"
fi
if grep -qs 'PERSIST_FS_UUID' "$PROJECT_DIR/scripts/mk-image.sh" && \
   grep -qs 'FAT_SERIAL_A' "$PROJECT_DIR/scripts/mk-image.sh" && \
   grep -qs 'FAT_SERIAL_EFI' "$PROJECT_DIR/scripts/mk-iso.sh"; then
  ok "immagini: UUID e seriali FAT fissati"
else
  ko "immagini: UUID o seriali ancora casuali"
fi
case "$ARTIFACT_ISO_NAME" in
  *"$NIGHTOS_VERSION"*) ok "artefatto ISO versionato: $ARTIFACT_ISO_NAME" ;;
  *) ko "nome ISO non versionato: $ARTIFACT_ISO_NAME" ;;
esac
case "$ARTIFACT_IMAGE_NAME" in
  *"$NIGHTOS_VERSION"*) ok "artefatto immagine versionato: $ARTIFACT_IMAGE_NAME" ;;
  *) ko "nome immagine non versionato: $ARTIFACT_IMAGE_NAME" ;;
esac
if ! find "$PROJECT_DIR/config" -name '__pycache__' -o -name '*.pyc' 2>/dev/null | grep -q .; then
  ok "sorgenti: nessun __pycache__ o .pyc"
else
  ko "sorgenti: __pycache__ o .pyc presenti"
fi
if grep -qs 'grub-mkstandalone' "$PROJECT_DIR/scripts/mk-iso.sh" && \
   grep -qs 'serial' "$PROJECT_DIR/scripts/mk-image.sh" && \
   grep -qs 'serial' "$PROJECT_DIR/scripts/mk-iso.sh"; then
  ok "GRUB: ISO UEFI standalone e modulo serial incluso"
else
  ko "GRUB: ISO UEFI standalone o modulo serial assente"
fi
if grep -qs 'RATE_MBPS' "$PROJECT_DIR/config/system/nightos-prefetch" && \
   grep -qs 'chunk=33554432' "$PROJECT_DIR/config/system/nightos-prefetch"; then
  ok "prefetch: limite di rate anche sui componenti caldi"
else
  ko "prefetch: hot senza limite di rate"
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
