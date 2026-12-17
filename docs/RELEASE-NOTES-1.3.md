# NightOS 1.3

Rilascio del 6 dicembre 2026. NightOS 1.3 e' una distribuzione Linux
portatile basata su Debian 13 "trixie", con desktop XFCE, pensata per essere
avviata da USB o ISO senza installare nulla sul disco interno.

## Novita'

- Versione centralizzata in `config/build.conf`; `/etc/nightos-release`,
  `/etc/os-release`, GRUB, nome degli artefatti e updater ricevono la stessa
  versione senza fallback fissi.
- Aggiornamento A/B con attivazione dello slot inattivo, tre avvii di prova,
  conferma dello slot sano e rollback automatico.
- Verifica Ed25519 del manifest e SHA-256/dimensione di ogni componente
  (immagine, kernel, initramfs, GRUB, recovery, bootloader UEFI e BIOS).
- Download riprendibile; un trasferimento interrotto viene ripreso con Range
  senza attivare uno slot incompleto.
- Persistenza dei dati su partizione ext4 dedicata (`NIGHTOS-PERSIST`) e
  partizione di sistema read-only in SquashFS.
- Supporto BIOS Legacy e UEFI dallo stesso supporto.
- Nemo come file manager, Konsole come terminale, Firefox ESR come browser e
  LibreOffice per la produttivita'. Nessun client di posta predefinito.
- Riparazione dell'area di avvio BIOS per i supporti 1.2 gia' scritti:
  `sudo scripts/repair-bios-boot.sh --image /dev/sdX --yes`.

## Correzioni e miglioramenti

- Immagine e greeter mostrano la versione 1.3, incluso il wallpaper.
- Permessi dei sorgenti normalizzati; file temporanei creati con `mktemp`.
- Menu GRUB, recovery e initramfs verificati staticamente (431 controlli).
- Gestione D-Bus, PolicyKit, cestino, montaggio volumi e layout tastiera
  italiano/inglese allineati a XFCE.
- Updater piu' robusto: spazio insufficiente, downgrade, manifest malformato,
  architettura errata, payload incompleto e interruzioni vengono rifiutati
  senza toccare lo slot attivo.

## Compatibilita' e aggiornamento

- `sudo update nightos` installa una release NightOS firmata nello slot
  inattivo (immagine, kernel, initramfs, GRUB e bootloader). E' diverso da
  `sudo nightos-update`, che aggiorna i pacchetti Debian del sistema corrente.
- I supporti 1.1/1.2 con layout a tre partizioni vengono aggiornati in place;
  il primo aggiornamento completa anche la catena di avvio `/boot/a`.
- I supporti 1.0 a partizione singola non sono aggiornabili A/B: l'updater
  rifiuta e indica `sudo nightos-migrate-ab`.
- **Limitazione nota:** l'immagine originale NightOS 1.2 non e' disponibile
  nel repository ne' nelle release GitHub. La compatibilita' 1.2 -> 1.3 non e'
  stata verificata nel collaudo finale e non viene dichiarata come testata.
  Il layout 1.1/1.2 e' supportato dal codice e dai controlli statici, ma per
  una migrazione da 1.2 si raccomanda un backup dei dati prima dell'update.

## Download e installazione

La release GitHub contiene:

- `NightOS-1.3-x86_64.iso` — ISO ibrida per BIOS e UEFI.
- `NightOS-1.3.img.gz` — immagine USB da 8 GiB, compressa per rispettare il
  limite GitHub di 2 GiB per asset; decomprimere prima della scrittura.
- `nightos.squashfs`, `nightos-update.txt`, `nightos-update.txt.sig` e gli
  altri componenti firmati usati dall'updater.
- `SHA256SUMS-1.3` e `NightOS-1.3.img.gz.sha256`.

Verifica:

```sh
sha256sum -c SHA256SUMS-1.3
gzip -t NightOS-1.3.img.gz
sha256sum -c NightOS-1.3.img.gz.sha256
```

Scrittura dell'immagine decompressa (sostituire `/dev/sdX` con il dispositivo
USB corretto, non una partizione):

```sh
gzip -dc NightOS-1.3.img.gz | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
```

La ISO puo' essere scritta con `dd` o con lo script sicuro del progetto. Al
primo avvio il wizard chiede lingua, account e password; la scelta viene
salvata sulla partizione persistente.

## Recupero

Dal menu GRUB sono disponibili la voce di avvio precedente e il menu di
recupero (controllo persistenza, shell di emergenza, ritorno al menu). Per i
supporti BIOS 1.2 usare lo script di riparazione indicato sopra. In caso di
slot difettoso, dopo tre tentativi GRUB avvia automaticamente lo slot
precedente.

## Firma

Il manifest e l'updater sono firmati con la chiave Ed25519 ufficiale del
progetto. La chiave privata non e' inclusa nel repository, negli asset o nei
log. La chiave pubblica distribuita e' `config/system/update-pubkey.pem`.

## Limitazioni

- Il collaudo finale non ha potuto eseguire il passaggio 1.2 -> 1.3 per
  assenza dell'immagine originale 1.2.
- L'interruzione durante la preparazione dello slot e' stata tentata ma non
  riprodotta in modo valido; download interrotto e ripresa Range sono
  verificati.
- Il rollback UEFI non e' stato ripetuto nel collaudo finale (BIOS verificato).
- Non sono stati eseguiti test su hardware fisico o su chiavette reali.
