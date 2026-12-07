#!/bin/bash
# NightOS - configurazione del rootfs, eseguito DENTRO il chroot
# (via: unshare -r --mount --pid --fork chroot <rootfs> /bin/bash /tmp/nightos-config/configure-rootfs.sh)
# Deve essere idempotente: puo' essere rieseguito sulla stessa rootfs.
set -Eeuo pipefail

CONFIG="${1:-/tmp/nightos-config}"
# Versione e data arrivano dall'ambiente preparato da apply-config.sh, che le
# legge da config/build.conf: nessun valore duplicato nel chroot.
NIGHTOS_VERSION="${NIGHTOS_VERSION:?NIGHTOS_VERSION non impostata}"
NIGHTOS_SOURCE_DATE="${NIGHTOS_SOURCE_DATE:-2026-12-05T00:00:00Z}"
LIBREWOLF_VERSION="${LIBREWOLF_VERSION:-161.0-1}"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1796428800}"
export NIGHTOS_SOURCE_DATE LIBREWOLF_VERSION SOURCE_DATE_EPOCH
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
log() { printf '\033[1;36m[configure]\033[0m %s\n' "$*"; }

[ -d "$CONFIG" ] || { echo "ERRORE: $CONFIG non trovato" >&2; exit 1; }

log "hostname / hosts"
echo "nightos" > /etc/hostname
cat > /etc/hosts <<'EOF'
127.0.0.1   localhost
127.0.1.1   nightos nightos.local
::1         localhost ip6-localhost ip6-loopback
EOF

log "rimozione del meta-pacchetto cinnamon e delle sue dipendenze orfane"
# cinnamon e' arrivato come dipendenza automatica di un vecchio elenco e non e'
# richiesto da nessun componente: la sessione e' XFCE. Con lui se ne vanno ~160
# pacchetti automatici rimasti senza utilizzatori (~300 MiB installati); apt
# decide l'insieme dai dati di dpkg, non da una lista scritta a mano.
apt-get purge -y cinnamon >/dev/null 2>&1 || true
apt-get autoremove -y --purge >/dev/null 2>&1 || true

log "pacchetti di supporto: SFTP, VA-API Intel precedente, manuali"
EXTRA_PKGS="openssh-client i965-va-driver man-db"
extra_missing=""
for p in $EXTRA_PKGS; do
  dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' \
    || extra_missing="$extra_missing $p"
done
if [ -n "$extra_missing" ]; then
  log "  da installare:$extra_missing"
  apt-get update -qq || { echo "ERRORE: indici APT non aggiornabili (pacchetti di supporto)" >&2; exit 1; }
  apt-get install -y --no-install-recommends $EXTRA_PKGS \
    || { echo "ERRORE: installazione dei pacchetti di supporto non riuscita" >&2; exit 1; }
else
  log "  gia' installati"
fi

log "locale: inglese predefinito, italiano selezionabile al primo avvio"
# Entrambi i locale sono generati: il primo avvio sceglie la lingua e deve
# poter passare dall'inglese all'italiano senza rigenerare nulla a runtime
# (locale-gen scriverebbe nell'overlay, cioe' in RAM o sulla USB).
if [ -f /etc/locale.gen ]; then
  sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
  sed -i 's/^# *it_IT.UTF-8 UTF-8/it_IT.UTF-8 UTF-8/' /etc/locale.gen
  locale-gen >/dev/null 2>&1 || true
fi

log "riduzione di cataloghi di traduzione, documentazione e manuali"
# The system runs in English or Italian (chosen at first boot): only those two
# catalogs are kept, the others would take ~270 MB and are never read.
find /usr/share/locale -mindepth 1 -maxdepth 1 -type d \
  ! -name 'it*' ! -name 'en*' -exec rm -rf {} + 2>/dev/null || true
# Documentazione: resta il solo copyright di ogni pacchetto (licenze); le
# sottodirectory (esempi, changelog) se ne vanno intere.
find /usr/share/doc -mindepth 2 -maxdepth 2 ! -name copyright \
  -exec rm -rf {} + 2>/dev/null || true
find /usr/share/doc -mindepth 2 -maxdepth 2 -type d -empty -delete 2>/dev/null || true

mkdir -p /etc/default
# Inglese predefinito assoluto: primo avvio, greeter, sessione XFCE, menu,
# notifiche e messaggi di sistema partono in inglese. nightos-firstboot
# riscrive questi file se l'utente sceglie l'italiano.
printf 'LANG=en_US.UTF-8\nLC_ALL=en_US.UTF-8\n' > /etc/default/locale
printf 'LANG=en_US.UTF-8\nCODE=en_US.UTF-8\n' > /etc/locale.conf
cat > /etc/default/keyboard <<'EOF'
XKBMODEL="pc105"
XKBLAYOUT="it,us"
XKBVARIANT=""
XKBOPTIONS="grp:alt_shift_toggle"
BACKSPACE="guess"
EOF
# Il server X non legge /etc/default/keyboard: senza questo file resta sul
# layout compilato (us). Viene rigenerato da nightos-firstboot/nightos-keyboard.
install -d -m 0755 /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/00-keyboard.conf <<'EOF'
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbModel" "pc105"
    Option "XkbLayout" "it,us"
    Option "XkbVariant" ""
    Option "XkbOptions" "grp:alt_shift_toggle"
EndSection
EOF
cat > /etc/default/console-setup <<'EOF'
ACTIVE_CONSOLES="/dev/tty[1-6]"
CHARMAP="UTF-8"
CODESET="Lat15"
FONTFACE="Fixed"
FONTSIZE="8x16"
EOF
# Layout della console: console-setup (setupcon) applica XKBLAYOUT di
# /etc/default/keyboard anche alla console. Italiano predefinito, inglese
# selezionabile con 'sudo nightos-keyboard --console us'. /etc/vconsole.conf
# non si tocca: su Debian e' un symlink a /etc/default/keyboard e scriverlo
# cancellerebbe la configurazione della tastiera (successo in questa sessione).

log "migrazione da MyLinux Portable 0.2 (solo se il rootfs e' quello vecchio)"
# Un rootfs costruito prima della rinomina contiene ancora utente, comandi e
# configurazioni con il nome mylinux: qui vengono rinominati o rimossi una volta
# sola. Su un rootfs nuovo questi comandi non trovano nulla (idempotente).
# Nessun account viene creato qui: lo crea nightos-firstboot al primo avvio,
# con il nome e la password scelti dall'utente. Questo blocco rimuove solo i
# residui delle versioni con l'utente precreato.
rm -f /etc/mylinux-release /etc/sudoers.d/90-mylinux /etc/profile.d/mylinux-path.sh
rm -f /etc/lightdm/lightdm.conf.d/50-mylinux.conf
rm -f /etc/lightdm/lightdm-gtk-greeter.conf.d/50-mylinux.conf
rm -f /etc/xdg/autostart/mylinux-wallpaper.desktop /usr/local/bin/mylinux-wallpaper
rm -f /etc/nftables/mylinux.nft /etc/systemd/system/mylinux-firewall.service
rm -f /etc/systemd/system/mylinux-memory-guard.service
rm -f /etc/systemd/system/mylinux-memory-guard.timer
rm -f /etc/systemd/system/lightdm.service.d/50-mylinux-dri.conf
rm -f /etc/systemd/system/serial-getty@ttyS0.service.d/50-mylinux-condition.conf
rm -f /etc/systemd/system/multi-user.target.wants/mylinux-firewall.service
rm -f /etc/systemd/system/timers.target.wants/mylinux-memory-guard.timer
rm -rf /usr/share/mylinux /var/lib/mylinux /usr/share/backgrounds/mylinux
rm -f /usr/local/sbin/mylinux-*
# drop-in di systemd rimasti con il nome vecchio (aggiornamento di un rootfs 0.2)
for d in /etc/systemd/journald.conf.d /etc/systemd/logind.conf.d \
         /etc/systemd/system/lightdm.service.d \
         /etc/systemd/system/serial-getty@ttyS0.service.d; do
  if [ -d "$d" ]; then rm -f "$d"/*mylinux*; fi
done

log "gruppi di sistema per l'utente che verra' creato al primo avvio"
# alcuni gruppi esistono solo se sono installati i pacchetti che li forniscono:
# li creiamo con i GID standard Debian quando possibile (i permessi dei device
# sono assegnati per nome dai regolamenti udev, quindi il nome e' cio' che conta).
ensure_group() {
  name="$1"; gid="${2:-}"
  getent group "$name" >/dev/null && return 0
  if [ -n "$gid" ]; then groupadd -g "$gid" "$name" 2>/dev/null || groupadd -f "$name"; else groupadd -f "$name"; fi
}
ensure_group audio 29
ensure_group video 44
ensure_group plugdev 46
ensure_group netdev 108
ensure_group lp 7
ensure_group scanner 110
ensure_group adm 4
ensure_group systemd-journal
ensure_group bluetooth 119
ensure_group sudo 27
passwd -l root >/dev/null 2>&1 || true   # root non effettua login

# residuo delle versioni con l'utente precreato: "NP" = nessuna password, quindi
# e' l'account del build e non un utente vero (che qui non puo' esistere).
if id nightos >/dev/null 2>&1 && \
   [ "$(passwd -S nightos 2>/dev/null | awk '{print $2}')" = "NP" ]; then
  userdel -r nightos 2>/dev/null || { userdel nightos 2>/dev/null; rm -rf /home/nightos; }
  getent group nightos >/dev/null && groupdel nightos 2>/dev/null
  log "  rimosso l'utente precreato nightos (password vuota, nessun dato da conservare)"
fi

log "sudo per il gruppo sudo, con password (l'utente creato al primo avvio vi appartiene)"
# La policy e' sul gruppo: non dipende dal nome scelto dall'utente e non va
# riscritta quando l'account viene creato, adottato o rinominato. La password
# resta obbligatoria: il primo utente e' amministratore, non un privilegio
# silenzioso per chiunque usi la sessione.
install -d -m 0755 /etc/sudoers.d
# La regola %sudo ALL e' gia' in /etc/sudoers del pacchetto: ripeterla qui
# produceva due voci identiche in sudo -l. Si aggiunge solo il default utile
# alle sessioni non interattive; la password resta obbligatoria.
cat > /etc/sudoers.d/90-nightos <<'EOF'
Defaults:%sudo !requiretty
EOF
chmod 0440 /etc/sudoers.d/90-nightos
visudo -c >/dev/null 2>&1 || { echo "ERRORE: sudoers non valido" >&2; exit 1; }

# La regola udev di alsa-utils nella snapshot Debian ha due LABEL identiche
# (alsa_restore_go) e nessuna alsa_restore_std: udev segnala GOTO senza label
# a ogni avvio. Un override in /etc corregge solo la seconda label, senza
# toccare il file del pacchetto e senza perdere il restore ALSA.
if [ -f /usr/lib/udev/rules.d/90-alsa-restore.rules ]; then
  install -d -m 0755 /etc/udev/rules.d
  awk '
    /^LABEL="alsa_restore_go"$/ { n++; if (n == 2) { print "LABEL=\"alsa_restore_std\""; next } }
    { print }
  ' /usr/lib/udev/rules.d/90-alsa-restore.rules > /etc/udev/rules.d/90-alsa-restore.rules
  chmod 0644 /etc/udev/rules.d/90-alsa-restore.rules
  log "  override udev ALSA: seconda label alsa_restore_go -> alsa_restore_std"
fi

log "home di build rimossa: l'immagine parte senza account"
# Alcuni strumenti eseguiti nel chroot usano $HOME dell'utente del host e
# creano /home/<utente> nell'albero. Senza questa pulizia la directory finisce
# nello squashfs: appartiene a uid 1000 (lo stesso uid del primo account creato
# dall'utente) e contiene i file di un'altra persona. /home deve essere vuota e
# di root, come in una Debian appena installata.
if [ -d /home ]; then
  find /home -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true
fi
install -d -o root -g root -m 0755 /home
# Nessun account utente nell'immagine: lo crea nightos-firstboot al primo avvio.
# Un utente con una shell reale e uid >= 1000 renderebbe falsa quella premessa
# (e il primo avvio adotterebbe quell'account invece di crearne uno nuovo).
_shipped_users=$(awk -F: '$3 >= 1000 && $3 < 65534 && $7 !~ /(nologin|false|sync)$/ {print $1" ("$3")"}' /etc/passwd)
if [ -n "$_shipped_users" ]; then
  echo "ERRORE: l'immagine contiene account utente: $_shipped_users" >&2
  echo "  l'account viene creato da nightos-firstboot al primo avvio" >&2
  exit 1
fi
unset _shipped_users

log "prima configurazione: l'account viene creato al primo avvio"
# Nessun autologin e nessun utente precreato: al primo avvio il wizard gira
# prima del display manager, poi si accede con la password scelta. Il wizard
# scrive il marcatore nella persistenza, quindi agli avvii successivi non
# ricompare; in modalita' temporanea ricompare a ogni avvio, come deve.
cat > /etc/systemd/system/nightos-firstboot.service <<'EOF'
[Unit]
Description=NightOS first setup (language and account)
After=local-fs.target systemd-user-sessions.service
Before=lightdm.service getty@tty1.service serial-getty@ttyS0.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/nightos-firstboot
StandardInput=null

[Install]
WantedBy=multi-user.target
EOF
install -d -m 0755 /etc/lightdm/lightdm.conf.d
cat > /etc/lightdm/lightdm.conf.d/50-nightos.conf <<'EOF'
[Seat:*]
# no autologin: sign in with the account created at first boot
user-session=xfce
greeter-session=lightdm-gtk-greeter
EOF

log "fstab (root = overlay dell'initramfs)"
cat > /etc/fstab <<'EOF'
# NightOS: the root is an overlay prepared by the initramfs.
# The persistent partition is mounted by the initramfs on /run/nightos/persist.
proc       /proc      proc    defaults                    0 0
sysfs      /sys       sysfs   defaults                    0 0
devpts     /dev/pts   devpts  gid=5,mode=620              0 0
tmpfs      /tmp       tmpfs   defaults,nosuid,nodev,size=2G 0 0
EOF

log "firewall nftables (policy inbound: drop)"
install -d -m 0755 /etc/nftables
install -m 0644 "$CONFIG/nftables/nightos.nft" /etc/nftables/nightos.nft
cat > /etc/systemd/system/nightos-firewall.service <<'EOF'
[Unit]
Description=NightOS firewall (nftables)
After=network-pre.target
Wants=network-pre.target
Before=network.target

[Service]
Type=oneshot
ExecStart=/usr/sbin/nft -f /etc/nftables/nightos.nft
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

log "journal volatile (i log finiscono nell'overlay/RAM)"
install -d -m 0755 /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/50-nightos.conf <<'EOF'
[Journal]
Storage=volatile
RuntimeMaxUse=64M
EOF

log "installazione comandi NightOS"
install -d -m 0755 /usr/local/sbin
# libreria condivisa: percorsi, etichette e ricerche dei dispositivi usate da
# piu' comandi (una sola copia, sorgente in config/system/lib/)
# Ogni libreria di config/system/lib/ viene installata col nome senza il
# prefisso nightos-: nightos-common.sh -> common.sh, nightos-initramfs.sh ->
# initramfs.sh. Nessun elenco da aggiornare quando se ne aggiunge una.
if [ -d "$CONFIG/lib" ]; then
  install -d -m 0755 /usr/local/lib/nightos
  for f in "$CONFIG"/lib/nightos-*.sh; do
    [ -f "$f" ] || continue
    install -m 0644 "$f" "/usr/local/lib/nightos/$(basename "$f" | sed 's/^nightos-//')"
  done
fi
# Unica sorgente dell'elenco: i file presenti in config/system. Un comando nuovo
# viene installato, copiato per --repair e messo nel manifest senza toccare
# nessun altro elenco (prima la lista era ripetuta in quattro punti e i comandi
# aggiunti dopo restavano fuori da verifica e ripristino).
COMPONENTS=$(cd "$CONFIG" && ls -1 nightos-* 2>/dev/null | tr '\n' ' ')
for f in $COMPONENTS; do
  if [ -f "$CONFIG/$f" ]; then install -m 0755 "$CONFIG/$f" "/usr/local/sbin/$f"; fi
done
# I comandi che servono a chi usa il sistema (non solo a root) stanno anche in
# /usr/local/bin: /usr/local/sbin non e' nel PATH degli utenti normali, dove
# 'nightos-version' risultava "comando non trovato" senza sudo.
install -d -m 0755 /usr/local/bin
if [ -f "$CONFIG/nightos-version" ]; then
  install -m 0755 "$CONFIG/nightos-version" /usr/local/bin/nightos-version
fi

log "comando 'update nightos'"
# In questa immagine non esiste un comando 'update': la build lo verifica in
# tutte le directory del PATH e si ferma invece di sovrascrivere un binario
# Debian o di creare due comandi con lo stesso nome.
for d in /bin /sbin /usr/bin /usr/sbin; do
  if [ -e "$d/update" ]; then
    echo "ERRORE: $d/update esiste gia' (conflitto con il comando di aggiornamento)" >&2
    exit 1
  fi
done
install -d -m 0755 /usr/local/bin /usr/share/nightos/update
install -m 0755 "$CONFIG/update" /usr/local/bin/update
# Solo materiale PUBBLICO di verifica: la chiave privata di firma non entra
# nell'immagine ne' nel repository.
if [ -f "$CONFIG/update-pubkey.pem" ]; then
  install -m 0644 "$CONFIG/update-pubkey.pem" /usr/share/nightos/update/pubkey.pem
else
  echo "ERRORE: chiave pubblica di aggiornamento assente ($CONFIG/update-pubkey.pem)" >&2
  exit 1
fi

log "servizio di conferma dello slot (A/B)"
cat > /etc/systemd/system/nightos-slot-health.service <<'EOF'
[Unit]
Description=NightOS slot health check (conferma dell'aggiornamento A/B)
# Dopo il desktop: uno slot che arriva al login ma non apre la sessione non e'
# un aggiornamento riuscito. Senza conferma l'initramfs torna indietro da solo.
After=lightdm.service
ConditionPathExists=/run/nightos/slot

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nightos-slot-health

[Install]
WantedBy=graphical.target
EOF

log "guardie di avvio applicazioni (/usr/local/bin)"
# Precedono i binari Debian nel PATH: nessun file del pacchetto viene sostituito.
#  - xfce4-session-logout: una sola richiesta di uscita/spegnimento alla volta
#  - librewolf: rimuove i lock di profilo orfani senza toccare il profilo
# Il blocco della sessione non ha una guardia: lo esegue light-locker, chiamato
# da LockCommand nella configurazione di xfce4-session (meccanismo nativo).
# Ogni file di wrappers/ viene installato col proprio nome: nessun elenco da
# aggiornare quando se ne aggiunge uno.
install -d -m 0755 /usr/local/bin /usr/local/share/applications /usr/share/nightos/wrappers
# guardia della versione precedente: il binario non esiste piu' (Firefox e'
# stato sostituito da LibreWolf), quindi la copia va rimossa anche da un
# rootfs gia' configurato, prima che il manifest ne registri l'hash.
rm -f /usr/local/bin/firefox-esr /usr/share/nightos/wrappers/firefox-esr
# stesso motivo per la vecchia guardia xflock4: ora il blocco lo fa light-locker
rm -f /usr/local/bin/xflock4 /usr/share/nightos/wrappers/xflock4
for f in "$CONFIG"/wrappers/*; do
  [ -f "$f" ] || continue
  install -m 0755 "$f" "/usr/local/bin/$(basename "$f")"
  install -m 0755 "$f" "/usr/share/nightos/wrappers/$(basename "$f")"
done
# voce di menu del browser: Exec senza percorso assoluto, cosi' passa dalla
# guardia in /usr/local/bin (il .desktop del pacchetto punta al binario reale)
for f in "$CONFIG"/applications/*.desktop; do
  [ -f "$f" ] || continue
  install -m 0644 "$f" "/usr/local/share/applications/$(basename "$f")"
done

log "componenti di aggiornamento (copie originali per --repair)"
install -d -m 0755 /usr/share/nightos/components /usr/share/nightos/etc /usr/share/nightos/initramfs
for f in $COMPONENTS; do
  if [ -f "$CONFIG/$f" ]; then install -m 0755 "$CONFIG/$f" "/usr/share/nightos/components/$f"; fi
done

log "initramfs: nessun initrd Debian automatico (lo costruisce nightos-mkinitramfs)"
# initramfs-tools genererebbe /boot/initrd.img-<kver> a ogni aggiornamento del
# kernel: file inutili (NightOS usa il proprio init) scritti nello strato
# persistente, cioe' RAM o USB. Opzione documentata dal pacchetto.
install -d -m 0755 /etc/initramfs-tools
cat > /etc/initramfs-tools/update-initramfs.conf <<'EOF'
# NightOS: the Live system initramfs is built by nightos-mkinitramfs
# (init in /usr/share/nightos/initramfs/init) e copiato sulla partizione di
# avvio da nightos-boot-sync. L'initrd di Debian non viene usato.
update_initramfs=no
EOF
if [ -d "$CONFIG/lib" ]; then
  install -d -m 0755 /usr/share/nightos/components/lib
  for f in "$CONFIG"/lib/nightos-*.sh; do
    [ -f "$f" ] || continue
    install -m 0644 "$f" "/usr/share/nightos/components/lib/$(basename "$f" | sed 's/^nightos-//')"
  done
fi
# copie di riferimento: servono a 'nightos-update --repair'
if [ -f "$CONFIG/initramfs/init" ]; then
  install -m 0755 "$CONFIG/initramfs/init" /usr/share/nightos/initramfs/init
fi
if [ -f "$CONFIG/initramfs/shutdown" ]; then
  install -m 0755 "$CONFIG/initramfs/shutdown" /usr/share/nightos/initramfs/shutdown
fi
if [ -f "$CONFIG/grub/grub.cfg" ]; then
  install -m 0644 "$CONFIG/grub/grub.cfg" /usr/share/nightos/grub.cfg
fi
if [ -f "$CONFIG/grub/recovery.cfg" ]; then
  install -m 0644 "$CONFIG/grub/recovery.cfg" /usr/share/nightos/recovery.cfg
fi
# elenco dei moduli dell'initramfs: unica sorgente usata anche a runtime
if [ -f "$CONFIG/initramfs-modules.list" ]; then
  install -m 0644 "$CONFIG/initramfs-modules.list" /usr/share/nightos/initramfs-modules.list
fi
install -d -m 0755 /usr/share/nightos/etc/lightdm/lightdm.conf.d /usr/share/nightos/etc/nftables
install -d -m 0755 /usr/share/nightos/etc/systemd/system /usr/share/nightos/etc/xdg/autostart
if [ -f "$CONFIG/lightdm/lightdm.conf" ]; then
  install -m 0644 "$CONFIG/lightdm/lightdm.conf" /usr/share/nightos/etc/lightdm/lightdm.conf.d/50-nightos.conf
fi
if [ -f "$CONFIG/nftables/nightos.nft" ]; then
  install -m 0644 "$CONFIG/nftables/nightos.nft" /usr/share/nightos/etc/nftables/nightos.nft
fi
if [ -f /etc/systemd/system/nightos-firewall.service ]; then
  install -m 0644 /etc/systemd/system/nightos-firewall.service /usr/share/nightos/etc/systemd/system/
fi
for u in nightos-prefetch.service nightos-prefetch.timer nightos-firstboot.service nightos-keyboard.service; do
  [ -f "/etc/systemd/system/$u" ] && install -m 0644 "/etc/systemd/system/$u" /usr/share/nightos/etc/systemd/system/
done
if [ -f /etc/xdg/autostart/nightos-wallpaper.desktop ]; then
  install -m 0644 /etc/xdg/autostart/nightos-wallpaper.desktop /usr/share/nightos/etc/xdg/autostart/
fi

log "cataloghi di traduzione dei comandi NightOS"
# Sorgente: config/system/locale/it.po (formato standard). A runtime si installa
# una tabella "messaggio<TAB>traduzione": la build non ha msgfmt e un catalogo
# binario generato a mano sarebbe un rischio inutile (la lettura costa poche
# righe di codice e nessuna dipendenza in piu' nell'immagine).
if [ -d "$CONFIG/locale" ]; then
  install -d -m 0755 /usr/local/lib/nightos/catalog
  for po in "$CONFIG"/locale/*.po; do
    [ -f "$po" ] || continue
    lang=$(basename "$po" .po)
    python3 - "$po" "/usr/local/lib/nightos/catalog/$lang.tsv" <<'PY'
import ast, sys

def parse(path):
    out, msgid, msgstr, mode = [], None, None, None
    for raw in open(path, encoding='utf-8'):
        line = raw.rstrip('\n')
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        if line.startswith('msgid '):
            if msgid is not None and msgstr is not None:
                out.append((msgid, msgstr))
            msgid, msgstr, mode = ast.literal_eval(line[6:]), None, 'id'
        elif line.startswith('msgstr '):
            msgstr, mode = ast.literal_eval(line[7:]), 'str'
        elif line.startswith('"'):
            if mode == 'id':
                msgid += ast.literal_eval(line)
            elif mode == 'str':
                msgstr += ast.literal_eval(line)
    if msgid is not None and msgstr is not None:
        out.append((msgid, msgstr))
    # the entry with an empty msgid is the catalog header: not needed at runtime
    return [(i, s) for i, s in out if i and s and '\t' not in i and '\t' not in s]

entries = parse(sys.argv[1])
with open(sys.argv[2], 'w', encoding='utf-8') as f:
    for i, s in entries:
        f.write(i + '\t' + s + '\n')
print(f"  {sys.argv[2]}: {len(entries)} messaggi")
PY
  done
fi
  # il catalogo entra nel manifest: nightos-update --check ne verifica l'integrita'
  for f in /usr/local/lib/nightos/catalog/*.tsv; do
    [ -f "$f" ] && sha256sum "$f" >> /usr/share/nightos/manifest.sha256
  done

log "permessi speciali dei binari di sistema (setuid/setgid)"
# senza questi bit sudo, pkexec e l'helper di D-Bus non funzionano: l'estrazione
# del rootfs da un archivio come utente normale li rimuove (config/system-modes.list)
if [ -f "$CONFIG/system-modes.list" ]; then
  while read -r mode path; do
    case "$mode" in ''|'#'*) continue ;; esac
    if [ -e "$path" ]; then chmod "$mode" "$path"; fi
  done < "$CONFIG/system-modes.list"
fi

log "proprietari dei percorsi di sistema (lightdm, colord, mail, cron)"
# come i bit setuid, anche uid/gid dei pacchetti si perdono estraendo il rootfs
# senza privilegi: senza di essi il greeter di lightdm non parte (vedi config/system-owners.list)
if [ -f "$CONFIG/system-owners.list" ]; then
  while read -r owner mode path; do
    case "$owner" in ''|'#'*) continue ;; esac
    if [ -e "$path" ]; then
      chown -h "$owner" "$path" 2>/dev/null || true
      chmod "$mode" "$path"
    fi
  done < "$CONFIG/system-owners.list"
fi

log "versione della distribuzione (/etc/nightos-release e /etc/os-release)"
KVER_BUILD=$(ls /lib/modules 2>/dev/null | sort -V | tail -1)
[ -n "$KVER_BUILD" ] || { echo "ERRORE: nessun kernel in /lib/modules" >&2; exit 1; }
cat > /etc/nightos-release <<EOF
# sintassi compatibile con os-release(5)
NAME="NightOS"
PRETTY_NAME="NightOS ${NIGHTOS_VERSION}"
ID=nightos
VERSION_ID="${NIGHTOS_VERSION}"
NIGHTOS_VERSION=${NIGHTOS_VERSION}
NIGHTOS_BASE="Debian 13 trixie"
NIGHTOS_BUILD=$KVER_BUILD
NIGHTOS_BUILD_DATE="${NIGHTOS_SOURCE_DATE:-2026-12-05T00:00:00Z}"
NIGHTOS_KERNEL=$KVER_BUILD
EOF

log "identita' della distribuzione (/etc/os-release)"
# Gli strumenti leggono PRETTY_NAME da /etc/os-release, che ha precedenza su
# /usr/lib/os-release (os-release(5)), non da /etc/nightos-release: senza,
# l'interfaccia mostrava "Debian GNU/Linux 13". ID_LIKE=debian mantiene la
# compatibilita' con gli strumenti che distinguono le famiglie (apt, programmi
# di terze parti) e /etc/debian_version resta quello di Debian.
# base-files possiede ENTRAMBI i percorsi e nessuno dei due e' un conffile:
# senza diversion il primo aggiornamento di base-files riporterebbe Debian,
# cancellando il branding senza avvisare. Con la diversion il pacchetto scrive
# in /etc/os-release.distrib e il file di NightOS resta al suo posto.
if ! dpkg-divert --list /etc/os-release 2>/dev/null | grep -q .; then
  dpkg-divert --local --rename --add /etc/os-release >/dev/null
fi
rm -f /etc/os-release
cat > /etc/os-release <<EOF
PRETTY_NAME="NightOS ${NIGHTOS_VERSION}"
NAME="NightOS"
VERSION_ID="${NIGHTOS_VERSION}"
VERSION="${NIGHTOS_VERSION} (trixie)"
VERSION_CODENAME=trixie
ID=nightos
ID_LIKE=debian
EOF

log "manifest dei componenti (per nightos-update --check)"
install -d -m 0755 /var/lib/nightos
: > /usr/share/nightos/manifest.sha256
for f in $COMPONENTS; do
  [ -x "/usr/local/sbin/$f" ] && sha256sum "/usr/local/sbin/$f" >> /usr/share/nightos/manifest.sha256
done
for f in /usr/local/lib/nightos/*.sh; do
  [ -f "$f" ] && sha256sum "$f" >> /usr/share/nightos/manifest.sha256
done
for f in /usr/local/bin/*; do
  [ -f "$f" ] && sha256sum "$f" >> /usr/share/nightos/manifest.sha256
done
sha256sum /etc/lightdm/lightdm.conf.d/50-nightos.conf /etc/nftables/nightos.nft \
  /etc/systemd/system/nightos-firewall.service 2>/dev/null >> /usr/share/nightos/manifest.sha256 || true

log "guardia memoria: avviso se l'overlay in RAM si riempie"
install -d -m 0755 /etc/systemd/system
cat > /etc/systemd/system/nightos-memory-guard.service <<'EOF'
[Unit]
Description=NightOS memory guard
After=local-fs.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nightos-memory-guard

[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/nightos-memory-guard.timer <<'EOF'
[Unit]
Description=NightOS memory guard timer

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
EOF

log "parametri del kernel per il supporto USB"
# Scritture: il kernel scarica le pagine sporche ogni 5 s e ne tiene in attesa
# fino al 20% della RAM: su una chiavetta sono raffiche piccole e frequenti che
# tengono occupata la coda per secondi. Con writeback piu' rado (15 s), pagine
# scadute a 30 s e un tetto di 256 MiB la coda resta corta e le applicazioni
# non aspettano la fine di un burst. Il journal ext4 resta attivo: un'interruzione
# di corrente puo' perdere gli ultimi secondi di dati, mai la coerenza del
# filesystem.
# Letture: vfs_cache_pressure piu' basso tiene piu' a lungo dentry e inode, che
# sul supporto Live costano un accesso USB ciascuno.
install -d -m 0755 /etc/sysctl.d
cat > /etc/sysctl.d/90-nightos-io.conf <<'EOF'
vm.vfs_cache_pressure = 50
vm.dirty_writeback_centisecs = 1500
vm.dirty_expire_centisecs = 3000
vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
EOF

log "prefetch progressivo (caricamento intelligente in background)"
# Il sistema non viene copiato in RAM: questo servizio porta in page cache i
# componenti dell'uso ordinario e, in RAM Mode, l'immagine completa. Nasce da un
# timer (OnBootSec) e non da graphical.target: il desktop non lo aspetta mai.
# Priorita' I/O e CPU minime: mentre legge, il desktop resta reattivo.
cat > /etc/systemd/system/nightos-prefetch.service <<'EOF'
[Unit]
Description=NightOS progressive loading into cache
After=lightdm.service
ConditionPathExists=/run/nightos/squashfs

[Service]
Type=oneshot
# La lettura completa sono ~966 MiB: su una chiavetta USB 2.0 lenta supera
# qualunque timeout ragionevole. Il limite va disattivato esplicitamente,
# altrimenti systemd interromperebbe la lettura a metà e la cache resterebbe
# incompleta senza che nessuno lo dica.
TimeoutStartSec=infinity
Nice=19
CPUWeight=10
IOWeight=10
IOSchedulingClass=idle
IOSchedulingPriority=7
ExecStart=/usr/local/sbin/nightos-prefetch
EOF
cat > /etc/systemd/system/nightos-prefetch.timer <<'EOF'
[Unit]
Description=NightOS progressive loading (boot)

[Timer]
OnBootSec=10s
Unit=nightos-prefetch.service

[Install]
WantedBy=timers.target
EOF

log "PATH per i comandi NightOS (anche senza privilegi)"
install -d -m 0755 /etc/profile.d
cat > /etc/profile.d/nightos-path.sh <<'EOF'
# NightOS: i comandi di sistema sono in /usr/local/sbin
case ":$PATH:" in
    *:/usr/local/sbin:*) ;;
    *) PATH="/usr/local/sbin:$PATH"; export PATH ;;
esac
EOF

log "motd"
# Messaggio di accesso alla console: inglese come il resto del sistema. Il
# desktop (XFCE, Nemo, Konsole, LibreWolf) e' tradotto dai pacchetti Debian e
# segue la lingua scelta; questo file compare solo su un login da console.
cat > /etc/motd <<'EOF'

  NightOS - Live Linux with persistence on USB
  ----------------------------------------------------
  nightos-info        system status (RAM, overlay, persistence, network)
  nightos-save        flush data to the USB stick and show the result
  nightos-netcheck    network diagnosis (adapters, drivers, firmware, DHCP)
  nightos-persist     manage the persistent partition
  nightos-storage     used/free space, cache cleanup, data partition growth
  nightos-doctor      full read-only system check
  nightos-selftest    automated test of the core functions

  UPDATES (like a normal Debian):
  sudo nightos-update             update packages, kernel, initramfs and boot
  sudo nightos-upgrade            alias of nightos-update
  nightos-update --check          show what would be updated
  sudo nightos-update --rollback  return to the previous kernel/image
  sudo update nightos             install the latest NightOS release (A/B)
  nightos-version                 version and update status
  sudo nightos-backup / nightos-restore   back up and restore your data

  sudo <command>      administrator privileges (password required)

  Safe shutdown: sudo poweroff  (or the XFCE menu)

EOF

log "getty seriale (attivo solo se /dev/ttyS0 esiste: nessun errore su hardware senza seriale)"
install -d -m 0755 /etc/systemd/system/serial-getty@ttyS0.service.d
cat > /etc/systemd/system/serial-getty@ttyS0.service.d/50-nightos-condition.conf <<'EOF'
[Unit]
ConditionPathExists=/dev/ttyS0
EOF
systemctl enable serial-getty@ttyS0.service >/dev/null 2>&1 || true

log "blocco della sessione: light-locker"
# Il blocco lo esegue light-locker (chiamato da LockCommand in xfce4-session):
# il greeter di lightdm lasciava attiva la VT della sessione, quindi
# Ctrl+Alt+F7 riportava al desktop e il blocco era solo apparente.
# Serve l'installazione esplicita: un rootfs gia' creato non rilegge packages.list.
if ! dpkg-query -W -f='${Status}' light-locker 2>/dev/null | grep -q 'install ok installed'; then
  apt-get update -qq || { echo "ERRORE: indici APT non aggiornabili (serve light-locker)" >&2; exit 1; }
  apt-get install -y --no-install-recommends light-locker \
    || { echo "ERRORE: installazione di light-locker non riuscita" >&2; exit 1; }
fi

log "PolicyKit, shim file manager e accelerazione video"
# Un rootfs gia' creato non rilegge packages.list: questi componenti servono al
# dialogo di autorizzazione (volume di sistema), allo shim D-Bus di xfdesktop e
# alla decodifica video VA-API. L'elenco e' lo stesso di packages.list.
EXTRA_PKGS="mate-polkit gir1.2-gtk-3.0 mesa-va-drivers intel-media-va-driver vainfo"
extra_missing=""
for p in $EXTRA_PKGS; do
  dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' \
    || extra_missing="$extra_missing $p"
done
if [ -n "$extra_missing" ]; then
  log "  da installare:$extra_missing"
  apt-get update -qq || { echo "ERRORE: indici APT non aggiornabili (servono:$extra_missing)" >&2; exit 1; }
  apt-get install -y --no-install-recommends $EXTRA_PKGS \
    || { echo "ERRORE: installazione di$extra_missing non riuscita" >&2; exit 1; }
else
  log "  gia' installati: $EXTRA_PKGS"
fi

log "backend GVFS per SMB/SFTP e network:/// di Nemo"
# Un rootfs gia' creato non rilegge packages.list. gvfs da solo non include i
# backend: senza gvfs-backends Nemo non apre network:///, smb:// o sftp://.
# Non serve un server Samba: il pacchetto contiene solo i client GVFS.
GVFS_BACKENDS="gvfs-backends"
if ! dpkg-query -W -f='${Status}' "$GVFS_BACKENDS" 2>/dev/null | grep -q 'install ok installed'; then
  apt-get update -qq || { echo "ERRORE: indici APT non aggiornabili (serve $GVFS_BACKENDS)" >&2; exit 1; }
  apt-get install -y --no-install-recommends "$GVFS_BACKENDS" \
    || { echo "ERRORE: installazione di $GVFS_BACKENDS non riuscita" >&2; exit 1; }
else
  log "  gia' installato: $GVFS_BACKENDS"
fi

log "strumenti per aggiornamenti A/B e migrazione (curl, fdisk, dosfstools)"
# curl: download HTTPS con ripresa (Range) per il motore di aggiornamento;
# fdisk/dosfstools: sfdisk e mkfs.vfat usati dalla migrazione A/B. Sono gli
# unici strumenti aggiunti: niente jq, niente python per la rete.
UPDATE_TOOLS="curl fdisk dosfstools"
update_tools_missing=""
for p in $UPDATE_TOOLS; do
  dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' \
    || update_tools_missing="$update_tools_missing $p"
done
if [ -n "$update_tools_missing" ]; then
  log "  da installare:$update_tools_missing"
  apt-get update -qq || { echo "ERRORE: indici APT non aggiornabili (servono:$update_tools_missing)" >&2; exit 1; }
  apt-get install -y --no-install-recommends $UPDATE_TOOLS \
    || { echo "ERRORE: installazione di$update_tools_missing non riuscita" >&2; exit 1; }
fi

log "suite office: LibreOffice (Writer, Calc, Impress, Draw, Base, Math)"
# Serve l'installazione esplicita: un rootfs gia' creato non rilegge
# config/system/packages.list. L'elenco e' lo stesso del file, ridotto ai soli
# pacchetti della suite: le sei applicazioni, il backend GTK3 (dialoghi e tema di
# XFCE), il motore embedded di Base e le due lingue del sistema (l'inglese e'
# nativo, l'italiano porta interfaccia, guida e correttore ortografico).
# Nessun JRE: Base usa Firebird (C++), non HSQLDB che trascinerebbe openjdk.
OFFICE_PKGS="libreoffice-writer libreoffice-calc libreoffice-impress libreoffice-draw
libreoffice-base libreoffice-math libreoffice-gtk3 libreoffice-sdbc-firebird
libreoffice-l10n-it libreoffice-help-it libreoffice-help-en-us
hunspell-it hunspell-en-us hyphen-it hyphen-en-us"
office_missing=""
for p in $OFFICE_PKGS; do
  dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'install ok installed' \
    || office_missing="$office_missing $p"
done
if [ -n "$office_missing" ]; then
  log "  da installare:$office_missing"
  apt-get update -qq || { echo "ERRORE: indici APT non aggiornabili (LibreOffice richiede la rete in fase di build)" >&2; exit 1; }
  # l'elenco e' volutamente senza virgolette: apt vuole i pacchetti separati
  apt-get install -y --no-install-recommends $OFFICE_PKGS \
    || { echo "ERRORE: installazione di LibreOffice non riuscita" >&2; exit 1; }
else
  log "  gia' installato: $(dpkg-query -W -f='${Version}' libreoffice-writer 2>/dev/null)"
fi
# La suite non aggiunge servizi, demoni o voci di avvio automatico: quando le
# applicazioni sono chiuse non resta nulla in esecuzione (nessun quickstarter).

log "branding XFCE 1.0 (wallpaper, tema, pannello)"
if [ -d "$CONFIG/xfce" ]; then
  install -d -m 0755 /usr/share/backgrounds/nightos
  install -d -m 0755 /etc/xdg/xfce4/xfconf/xfce-perchannel-xml
  install -d -m 0755 /usr/local/share/applications
  install -m 0644 "$CONFIG/xfce/wallpaper.png" /usr/share/backgrounds/nightos/wallpaper.png
  # Icone ufficiali (luna su sfondo viola) in tutte le misure usate dal
  # sistema: il nome distributor-logo e' quello richiesto da whiskermenu per
  # il pulsante del menu, che senza queste icone restava senza logo.
  for f in "$CONFIG"/xfce/icons/nightos-logo-*.png; do
    [ -f "$f" ] || continue
    s=$(basename "$f" .png); s=${s##*-}
    install -d -m 0755 "/usr/share/icons/hicolor/${s}x${s}/apps"
    install -m 0644 "$f" "/usr/share/icons/hicolor/${s}x${s}/apps/nightos-logo.png"
    install -m 0644 "$f" "/usr/share/icons/hicolor/${s}x${s}/apps/distributor-logo.png"
  done
  if [ -f "$CONFIG/xfce/icons/nightos-logo-256.png" ]; then
    install -d -m 0755 /usr/share/pixmaps
    install -m 0644 "$CONFIG/xfce/icons/nightos-logo-256.png" /usr/share/pixmaps/nightos-logo.png
  fi
  if command -v gtk-update-icon-cache >/dev/null 2>&1; then
    gtk-update-icon-cache -q -t -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
  fi
  for f in "$CONFIG"/xfce/xfconf/*.xml; do
    if [ -f "$f" ]; then install -m 0644 "$f" /etc/xdg/xfce4/xfconf/xfce-perchannel-xml/; fi
  done
  # Menu principale: le utility con X-XFCE-SettingsDialog restano nel
  # Gestore delle impostazioni, che usa xfce-settings-manager.menu. L'override
  # evita la duplicazione nel solo menu principale.
  if [ -f "$CONFIG/xfce/menus/xfce-applications.menu" ]; then
    install -d -m 0755 /etc/xdg/menus
    if [ -e /etc/xdg/menus/xfce-applications.menu ] && \
       ! dpkg-divert --list /etc/xdg/menus/xfce-applications.menu 2>/dev/null | grep -q 'nightos'; then
      dpkg-divert --package nightos \
        --divert /etc/xdg/menus/xfce-applications.menu.libgarcon \
        --rename /etc/xdg/menus/xfce-applications.menu
    fi
    install -m 0644 "$CONFIG/xfce/menus/xfce-applications.menu" /etc/xdg/menus/xfce-applications.menu
  fi
  # Helper delle applicazioni preferite: i valori Debian di xfce4-helpers
  # puntano a thunderbird, thunar e wrapper non installati. Nemo, Konsole e
  # LibreWolf sono i programmi predefiniti di NightOS; non c'e' un client mail.
  if [ -f "$CONFIG/xfce/helpers.rc" ]; then
    install -d -m 0755 /etc/xdg/xfce4
    if [ -e /etc/xdg/xfce4/helpers.rc ] && \
       ! dpkg-divert --list /etc/xdg/xfce4/helpers.rc 2>/dev/null | grep -q 'nightos'; then
      dpkg-divert --package nightos \
        --divert /etc/xdg/xfce4/helpers.rc.xfce4-helpers \
        --rename /etc/xdg/xfce4/helpers.rc
    fi
    install -m 0644 "$CONFIG/xfce/helpers.rc" /etc/xdg/xfce4/helpers.rc
  fi
  if [ -f "$CONFIG/xfce/helpers/nightos-nemo.desktop" ]; then
    install -d -m 0755 /usr/share/xfce4/helpers
    install -m 0644 "$CONFIG/xfce/helpers/nightos-nemo.desktop" /usr/share/xfce4/helpers/nightos-nemo.desktop
  fi
  install -m 0755 "$CONFIG/xfce/nightos-wallpaper" /usr/local/bin/nightos-wallpaper
  install -d -m 0755 /etc/xdg/autostart
  cat > /etc/xdg/autostart/nightos-wallpaper.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=NightOS wallpaper
Comment=Apply the NightOS wallpaper to every monitor
Exec=/usr/local/bin/nightos-wallpaper
OnlyShowIn=XFCE;
NoDisplay=true
EOF
  install -d -m 0755 /etc/lightdm/lightdm-gtk-greeter.conf.d
  install -m 0644 "$CONFIG/xfce/lightdm-greeter.conf" /etc/lightdm/lightdm-gtk-greeter.conf.d/50-nightos.conf
  if [ ! -d /usr/share/themes/Adwaita ]; then
    echo "avviso: tema Adwaita assente (atteso con le librerie GTK)" >&2
  fi
else
  echo "avviso: $CONFIG/xfce assente, nessun branding" >&2
fi

log "file manager XFCE: shim D-Bus verso Nemo"
# xfdesktop usa org.xfce.FileManager/org.xfce.Trash; thunar-data fornisce il
# servizio ma il binario Thunar non e' installato. Lo shim possiede il nome e
# inoltra le operazioni a Nemo/GIO, senza cambiare il file manager predefinito.
install -m 0755 "$CONFIG/nightos-filemanager-service" /usr/local/bin/nightos-filemanager-service
install -d -m 0755 /usr/share/dbus-1/services
# I servizi Thunar e il servizio omonimo di Nemo non devono restare nella
# directory attiva: D-Bus scansiona la directory e due definizioni dello stesso
# nome rendevano org.freedesktop.FileManager1 non attivabile. I file vengono
# spostati fuori, non cancellati, e le sostituzioni restano tracciate da dpkg.
DISABLED_DBUS=/usr/share/nightos/disabled/dbus-services
install -d -m 0755 "$DISABLED_DBUS"
for s in org.xfce.FileManager.service org.xfce.Thunar.service \
         org.xfce.Thunar.FileManager1.service nemo.FileManager1.service; do
  if [ -e "/usr/share/dbus-1/services/$s" ] && \
     ! grep -q 'nightos-filemanager-service' "/usr/share/dbus-1/services/$s" 2>/dev/null; then
    dpkg-divert --package nightos --divert "$DISABLED_DBUS/$s" --rename "/usr/share/dbus-1/services/$s"
  fi
  # residui del vecchio schema di diversione (*.thunar): fuori dalla directory
  if [ -e "/usr/share/dbus-1/services/$s.thunar" ]; then
    mv -f "/usr/share/dbus-1/services/$s.thunar" "$DISABLED_DBUS/$s.thunar"
  fi
done
install -m 0644 "$CONFIG/dbus/org.xfce.FileManager.service" /usr/share/dbus-1/services/org.xfce.FileManager.service
install -m 0644 "$CONFIG/dbus/org.freedesktop.FileManager1.service" /usr/share/dbus-1/services/org.freedesktop.FileManager1.service

log "PolicyKit: agente di autenticazione nella sessione XFCE"
# UDisks2 richiede auth_admin_keep per i volumi di sistema: senza agente il
# dialogo non puo' comparire e il mount fallisce con "Not authorized".
[ -x /usr/libexec/polkit-mate-authentication-agent-1 ] \
  || { echo "ERRORE: agente polkit di mate-polkit assente" >&2; exit 1; }
install -d -m 0755 /etc/xdg/autostart
install -m 0644 "$CONFIG/autostart/nightos-polkit-agent.desktop" /etc/xdg/autostart/nightos-polkit-agent.desktop

log "tastiera: configurazione X e migrazione delle persistenza esistenti"
install -m 0755 "$CONFIG/nightos-keyboard" /usr/local/sbin/nightos-keyboard
cat > /etc/systemd/system/nightos-keyboard.service <<'EOF'
[Unit]
Description=NightOS keyboard layout for X
After=local-fs.target nightos-firstboot.service
Before=lightdm.service
ConditionPathExists=/etc/default/keyboard

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nightos-keyboard
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
install -m 0644 /etc/systemd/system/nightos-keyboard.service /usr/share/nightos/etc/systemd/system/

log "LibreWolf: decodifica video VA-API"
if [ -d /usr/share/librewolf ]; then
  install -d -m 0755 /usr/share/librewolf/defaults/pref
  install -m 0644 "$CONFIG/librewolf/nightos-vaapi.js" /usr/share/librewolf/defaults/pref/nightos-vaapi.js
fi

log "componenti da precaricare (elenco generato solo con i percorsi esistenti)"
# Sorgente unica della lista calda usata da nightos-prefetch: sono i file che la
# sessione legge nei primi istanti. Generata qui perche' solo a questo punto
# l'albero contiene davvero quei file (nessun elenco da aggiornare a mano).
: > /usr/share/nightos/prefetch.list
for p in \
  usr/bin/Xorg \
  usr/lib/xorg/modules/drivers/modesetting_drv.so \
  usr/lib/xorg/modules/drivers/amdgpu_drv.so \
  usr/lib/xorg/modules/drivers/nouveau_drv.so \
  usr/sbin/lightdm \
  usr/lib/x86_64-linux-gnu/libX11.so.6 \
  usr/lib/x86_64-linux-gnu/libxcb.so.1 \
  usr/lib/x86_64-linux-gnu/libgtk-3.so.0 \
  usr/lib/x86_64-linux-gnu/libgdk-3.so.0 \
  usr/lib/x86_64-linux-gnu/libglib-2.0.so.0 \
  usr/lib/x86_64-linux-gnu/libgio-2.0.so.0 \
  usr/lib/x86_64-linux-gnu/libgobject-2.0.so.0 \
  usr/lib/x86_64-linux-gnu/libcairo.so.2 \
  usr/lib/x86_64-linux-gnu/libpango-1.0.so.0 \
  usr/lib/x86_64-linux-gnu/libxfce4ui-2.so.0 \
  usr/bin/xfce4-session usr/bin/xfwm4 usr/bin/xfce4-panel \
  usr/bin/xfsettingsd usr/bin/xfdesktop usr/bin/xfconf-query \
  usr/bin/konsole usr/bin/nemo usr/share/librewolf/librewolf \
  usr/share/backgrounds/nightos/wallpaper.png \
  usr/share/themes/NightOS/gtk-3.0/gtk.css \
  usr/share/themes/Adwaita/gtk-3.0/gtk.css \
  usr/share/icons/Adwaita/index.theme \
  usr/share/fonts/truetype/dejavu/DejaVuSans.ttf \
  usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf \
  usr/share/xfce4/panel/plugins/whiskermenu.desktop; do
  [ -e "/$p" ] && echo "$p" >> /usr/share/nightos/prefetch.list
done
# Konsole carica molte librerie KF6/Qt e i suoi plugin: su USB a freddo sono
# letture sparse che possono dominare i primi secondi di avvio. Aggiungiamo al
# prefetch le dipendenze reali del binario (lette con ldd, quindi senza elenchi
# da mantenere a mano), i plugin e le cache di icone/font gia' presenti.
add_prefetch() {
  # il valore di ritorno resta 0 anche quando il file non esiste: la funzione
  # viene chiamata sotto set -e e un ultimo elemento assente non deve fermare
  # la configurazione. /lib e /lib64 sono collegamenti a usr/lib nell'immagine:
  # normalizziamo i percorsi di ldd per avere una sola forma nell'elenco.
  local p="$1"
  case "$p" in lib/*) p="usr/$p" ;; lib64/*) p="usr/$p" ;; esac
  if [ -e "/$p" ]; then echo "$p" >> /usr/share/nightos/prefetch.list; fi
  return 0
}
for bin in usr/bin/konsole usr/bin/kded6 usr/bin/kbuildsycoca6; do
  [ -x "/$bin" ] || continue
  while IFS= read -r lib; do
    add_prefetch "${lib#/}"
  done < <(ldd "/$bin" 2>/dev/null | awk '/=> \// {print $3}' || true)
done
for dir in \
  usr/lib/x86_64-linux-gnu/qt6/plugins/platforms \
  usr/lib/x86_64-linux-gnu/qt6/plugins/konsoleplugins \
  usr/lib/x86_64-linux-gnu/qt6/plugins/kf6/parts; do
  [ -d "/$dir" ] || continue
  find "/$dir" -maxdepth 1 -type f -name '*.so' -printf '%P\n' 2>/dev/null | while IFS= read -r f; do
    add_prefetch "$dir/$f"
  done
done
for f in \
  usr/lib/x86_64-linux-gnu/qt6/plugins/platforms/libqxcb.so \
  usr/lib/x86_64-linux-gnu/qt6/plugins/konsoleplugins/konsolepart.so \
  usr/share/icons/Adwaita/icon-theme.cache \
  usr/share/icons/hicolor/icon-theme.cache \
  usr/share/icons/breeze/index.theme \
  usr/share/icons/breeze/icon-theme.cache \
  usr/share/applications/org.kde.konsole.desktop; do
  add_prefetch "$f"
done
for f in /var/cache/fontconfig/*.cache-*; do
  [ -e "$f" ] && add_prefetch "${f#/}"
done
log "  $(wc -l < /usr/share/nightos/prefetch.list) file nell'elenco"

log "browser predefinito: LibreWolf (repository ufficiale del progetto)"
# LibreWolf non e' nei repository Debian. Sorgente e pin stanno nel progetto
# (config/system/apt); la chiave no: si scarica dal sito ufficiale e si accetta
# solo se l'impronta coincide con quella attesa. Cosi' il progetto non contiene
# un blob binario che invecchia in silenzio, e alla rotazione della chiave la
# build si ferma indicando l'impronta nuova invece di fallire dentro apt.
LIBREWOLF_KEY_URL="https://repo.librewolf.net/pubkey.gpg"
LIBREWOLF_KEY_FP="662E3CDD6FE329002D0CA5BB40339DD82B12EF16"
command -v python3 >/dev/null 2>&1 \
  || { echo "ERRORE: python3 assente, serve per scaricare la chiave del browser" >&2; exit 1; }
command -v gpg >/dev/null 2>&1 \
  || { echo "ERRORE: gpg assente, serve per verificare la chiave del browser" >&2; exit 1; }
install -d -m 0755 /etc/apt/keyrings /etc/apt/sources.list.d /etc/apt/preferences.d
if ! python3 - "$LIBREWOLF_KEY_URL" /tmp/librewolf.gpg <<'PY'
import sys, urllib.request
with urllib.request.urlopen(sys.argv[1], timeout=120) as r:
    data = r.read()
with open(sys.argv[2], "wb") as f:
    f.write(data)
PY
then
  echo "ERRORE: chiave del repository LibreWolf non scaricabile da $LIBREWOLF_KEY_URL" >&2
  exit 1
fi
# gpg vuole un homedir scrivibile: dentro la namespace di build HOME punta
# all'utente del host e non e' accessibile, quindi se ne usa uno temporaneo.
GNUPG_TMP=$(mktemp -d /tmp/gnupg.XXXXXX)
got_fp=$(GNUPGHOME="$GNUPG_TMP" gpg --show-keys --with-colons /tmp/librewolf.gpg 2>/dev/null \
         | awk -F: '/^fpr:/{print $10; exit}' || true)
rm -rf "$GNUPG_TMP"
if [ "$got_fp" != "$LIBREWOLF_KEY_FP" ]; then
  echo "ERRORE: impronta della chiave del browser inattesa" >&2
  echo "  attesa:  $LIBREWOLF_KEY_FP" >&2
  echo "  trovata: ${got_fp:-illeggibile}" >&2
  echo "  Se LibreWolf ha ruotato la chiave, verifica la nuova impronta sul sito" >&2
  echo "  ufficiale e aggiorna LIBREWOLF_KEY_FP in scripts/configure-rootfs.sh." >&2
  exit 1
fi
install -m 0644 /tmp/librewolf.gpg /etc/apt/keyrings/librewolf.gpg
rm -f /tmp/librewolf.gpg
log "  chiave scaricata e verificata: $LIBREWOLF_KEY_FP"
install -m 0644 "$CONFIG/apt/librewolf.sources" /etc/apt/sources.list.d/librewolf.sources
install -m 0644 "$CONFIG/apt/librewolf.pref" /etc/apt/preferences.d/librewolf.pref
if dpkg-query -W -f='${Status}' librewolf 2>/dev/null | grep -q 'install ok installed'; then
  log "  gia' installato: $(dpkg-query -W -f='${Version}' librewolf)"
else
  apt-get update -qq || { echo "ERRORE: indici APT non aggiornabili (LibreWolf richiede la rete in fase di build)" >&2; exit 1; }
  apt-get install -y --no-install-recommends "librewolf=${LIBREWOLF_VERSION}" \
    || { echo "ERRORE: installazione di LibreWolf ${LIBREWOLF_VERSION} non riuscita" >&2; exit 1; }
fi
log "rimozione di Firefox ESR (sostituito da LibreWolf)"
if dpkg-query -W -f='${Status}' firefox-esr 2>/dev/null | grep -q 'install ok installed'; then
  apt-get purge -y firefox-esr >/dev/null 2>&1 || true
  apt-get autoremove -y --purge >/dev/null 2>&1 || true
fi
# la guardia di Firefox non ha piu' un binario da avviare: si toglie (come le
# copie di riferimento) anche da un rootfs costruito con la versione precedente
rm -f /usr/local/bin/firefox-esr /usr/share/nightos/wrappers/firefox-esr
if dpkg-query -W -f='${Status}' firefox-esr 2>/dev/null | grep -q 'install ok installed'; then
  echo "ERRORE: firefox-esr e' ancora installato: due browser configurati" >&2
  exit 1
fi

# Un solo browser e un solo terminale: le alternative Debian e le associazioni
# MIME di sistema puntano a quelli. Serve alle applicazioni che chiamano
# x-www-browser (menu di XFCE, "apri con", collegamenti di altri programmi) e
# a quelle che aprono un URL con xdg-open.
log "programmi predefiniti (terminale, browser, associazioni MIME)"
update-alternatives --install /usr/bin/x-terminal-emulator x-terminal-emulator /usr/bin/konsole 60 >/dev/null 2>&1 || true
update-alternatives --set x-terminal-emulator /usr/bin/konsole >/dev/null 2>&1 || true
if [ -x /usr/bin/librewolf ]; then
  update-alternatives --install /usr/bin/x-www-browser x-www-browser /usr/bin/librewolf 60 >/dev/null 2>&1 || true
  update-alternatives --set x-www-browser /usr/bin/librewolf >/dev/null 2>&1 || true
fi
install -d -m 0755 /etc/xdg
cat > /etc/xdg/mimeapps.list <<'EOF'
[Default Applications]
# Nemo e' il gestore file dell'ambiente: l'associazione esplicita evita che
# l'apertura di una cartella dipenda dall'ordine del cache MIME.
inode/directory=nemo.desktop;
x-scheme-handler/http=librewolf.desktop
x-scheme-handler/https=librewolf.desktop
x-scheme-handler/ftp=librewolf.desktop
text/html=librewolf.desktop
application/xhtml+xml=librewolf.desktop
# LibreOffice: ogni formato apre l'applicazione che lo gestisce. I .desktop sono
# quelli dei pacchetti Debian (nessun launcher duplicato nel progetto).
application/vnd.oasis.opendocument.text=libreoffice-writer.desktop
application/vnd.oasis.opendocument.text-template=libreoffice-writer.desktop
application/msword=libreoffice-writer.desktop
application/vnd.openxmlformats-officedocument.wordprocessingml.document=libreoffice-writer.desktop
application/rtf=libreoffice-writer.desktop
text/rtf=libreoffice-writer.desktop
application/vnd.oasis.opendocument.spreadsheet=libreoffice-calc.desktop
application/vnd.oasis.opendocument.spreadsheet-template=libreoffice-calc.desktop
application/vnd.ms-excel=libreoffice-calc.desktop
application/vnd.openxmlformats-officedocument.spreadsheetml.sheet=libreoffice-calc.desktop
text/csv=libreoffice-calc.desktop
application/vnd.oasis.opendocument.presentation=libreoffice-impress.desktop
application/vnd.oasis.opendocument.presentation-template=libreoffice-impress.desktop
application/vnd.ms-powerpoint=libreoffice-impress.desktop
application/vnd.openxmlformats-officedocument.presentationml.presentation=libreoffice-impress.desktop
application/vnd.oasis.opendocument.graphics=libreoffice-draw.desktop
application/vnd.oasis.opendocument.graphics-template=libreoffice-draw.desktop
# nessun lettore PDF nel sistema minimale: Draw apre i PDF (e li modifica)
application/pdf=libreoffice-draw.desktop
application/vnd.oasis.opendocument.formula=libreoffice-math.desktop
application/vnd.oasis.opendocument.database=libreoffice-base.desktop
EOF
# Il menu di XFCE e "apri con" leggono il cache dei .desktop: lo si rigenera qui
# senza dipendere dall'ordine dei trigger dei pacchetti (entrambe le directory,
# compresa quella dei launcher del progetto).
if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database -q /usr/share/applications >/dev/null 2>&1 || true
  update-desktop-database -q /usr/local/share/applications >/dev/null 2>&1 || true
fi

log "lightdm: attesa del dispositivo DRM (evita il crash di X all'avvio)"
install -d -m 0755 /etc/systemd/system/lightdm.service.d
cat > /etc/systemd/system/lightdm.service.d/50-nightos-dri.conf <<'EOF'
[Unit]
# Solo l'attesa del nodo DRM: systemd-udev-settle e' deprecato e blocca l'avvio
# per secondi (attende l'intera coda udev), mentre nightos-wait-dri aspetta
# esattamente cio' che serve a X, cioe' /dev/dri/card0, per un massimo di 8 s.

[Service]
ExecStartPre=-/usr/local/sbin/nightos-wait-dri
EOF

log "servizi"
systemctl enable lightdm.service >/dev/null 2>&1 || true
systemctl enable nightos-firstboot.service >/dev/null 2>&1 || true
systemctl enable nightos-keyboard.service >/dev/null 2>&1 || true
systemctl enable NetworkManager.service >/dev/null 2>&1 || true
systemctl enable nightos-firewall.service >/dev/null 2>&1 || true
systemctl enable nightos-memory-guard.timer >/dev/null 2>&1 || true
systemctl enable nightos-prefetch.timer >/dev/null 2>&1 || true
systemctl enable nightos-slot-health.service >/dev/null 2>&1 || true
systemctl disable ModemManager.service >/dev/null 2>&1 || true
systemctl mask systemd-firstboot.service >/dev/null 2>&1 || true
# NetworkManager avvia il proprio wpa_supplicant via D-Bus: il servizio
# standalone (abilitato dalla base Debian) contenderebbe la scheda WiFi.
systemctl mask wpa_supplicant.service >/dev/null 2>&1 || true
# Timer pensati per un sistema installato: su un Live scrivono nell'overlay in
# RAM (apt in background blocca inoltre gli aggiornamenti manuali).
for t in apt-daily.timer apt-daily-upgrade.timer dpkg-db-backup.timer \
         e2scrub_all.timer fstrim.timer man-db.timer; do
  systemctl disable "$t" >/dev/null 2>&1 || true
done
# Un'unita' mascherata non viene avviata, ma il collegamento di abilitazione
# lasciato dal pacchetto resta nella directory dei wants: si rimuove, cosi' lo
# stato del sistema e' coerente e non dipende dal fatto che il mask vinca.
rm -f /etc/systemd/system/multi-user.target.wants/wpa_supplicant.service \
      /etc/systemd/system/multi-user.target.wants/e2scrub_reap.service
# e2scrub lavora su volumi LVM: non esiste nulla da controllare su una chiavetta
systemctl mask e2scrub_reap.service >/dev/null 2>&1 || true
systemctl set-default graphical.target >/dev/null 2>&1 || true

log "machine-id vuoto (rigenerato ad ogni avvio live)"
: > /etc/machine-id

log "resolv.conf: rimuove i DNS della rete di build"
# apply-config.sh copia il resolv.conf dell'host per far funzionare apt nel
# chroot; non deve finire nell'immagine (indirizzi privati del build).
printf '# Managed by NetworkManager at boot\n' > /etc/resolv.conf

log "pulizia cache apt"
rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb 2>/dev/null || true

# Log della build (installazione pacchetti/alternative): non servono nel
# sistema finale e contengono timestamp che rendono diversa ogni squashfs.
# Le directory restano, i servizi le ricreeranno al primo uso.
log "pulizia log di build"
rm -f /var/log/alternatives.log /var/log/dpkg.log /var/log/dpkg.log.1 \
      /var/log/apt/eipp.log.xz /var/log/apt/history.log /var/log/apt/term.log \
      /var/log/faillog /var/log/lastlog /var/log/wtmp /var/log/btmp 2>/dev/null || true
mkdir -p /var/log/apt 2>/dev/null || true
# Cache di ldconfig: contiene dati dipendenti dagli mtime dell'installazione
# e non e' necessaria nell'immagine; systemd la rigenera al primo avvio.
rm -f /var/cache/ldconfig/aux-cache 2>/dev/null || true
ldconfig 2>/dev/null || true

log "configurazione completata"
