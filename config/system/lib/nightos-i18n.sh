# NightOS - messaggi localizzati dei comandi di sistema
# ---------------------------------------------------------------
# Sorgente: /usr/local/lib/nightos/i18n.sh
#
# L'inglese e' la lingua predefinita e anche la lingua sorgente dei messaggi:
# i testi inglesi sono nel codice. Il catalogo italiano si compila dal file
# standard config/system/locale/it.po e viene installato come tabella
# "messaggio<TAB>traduzione" in /usr/local/lib/nightos/catalog/it.tsv.
#
# Perche' una tabella e non un .mo: la build non ha msgfmt (solo gettext-runtime,
# assente dalle immagini minime) e un catalogo binario generato a mano e' un
# rischio inutile. Il formato resta lo standard .po nel progetto, la conversione
# e' meccanica e la lettura a runtime non richiede alcuna dipendenza.
#
# La lingua scelta al primo avvio sta in /var/lib/nightos/language (overlay di
# sistema nella partizione persistente): sopravvive al riavvio e viene letta qui
# invece di dipendere dall'ambiente della sessione (che cambia fra console
# seriale, terminale e servizi systemd).
#
# Chi la usa deve avere "set -u": tutte le variabili lette usano ${VAR:-}.
# ---------------------------------------------------------------

NIGHTOS_LANGUAGE_FILE=${NIGHTOS_LANGUAGE_FILE:-/var/lib/nightos/language}
NIGHTOS_CATALOG_DIR=${NIGHTOS_CATALOG_DIR:-/usr/local/lib/nightos/catalog}

# nightos_language: stampa "en" o "it" (inglese quando il marcatore manca)
nightos_language() {
    local l=""
    if [ -r "$NIGHTOS_LANGUAGE_FILE" ]; then
        l=$(sed -n '1s/[[:space:]]//g;p' "$NIGHTOS_LANGUAGE_FILE" 2>/dev/null)
    fi
    case "$l" in
        it|it_IT|it_IT.UTF-8) printf 'it' ;;
        *)                    printf 'en' ;;
    esac
}

# nightos_i18n_init: carica il catalogo della lingua scelta.
# Con l'inglese non si legge nulla: i messaggi nel codice sono gia' inglesi.
nightos_i18n_init() {
    NIGHTOS_LANG=$(nightos_language)
    export NIGHTOS_LANG
    unset NIGHTOS_MSG 2>/dev/null || true
    declare -gA NIGHTOS_MSG=()
    local cat="$NIGHTOS_CATALOG_DIR/$NIGHTOS_LANG.tsv" id str
    [ "$NIGHTOS_LANG" = "en" ] && return 0
    [ -r "$cat" ] || return 0
    while IFS=$'\t' read -r id str; do
        [ -n "$id" ] && NIGHTOS_MSG[$id]=$str
    done < "$cat"
}

# n_ "English message": messaggio nella lingua scelta (inglese se manca).
n_() {
    printf '%s' "${NIGHTOS_MSG[$1]-$1}"
}

# nightos_usage FILE FROM TO: stampa le righe FROM..TO di FILE nella lingua
# scelta. I comandi NightOS documentano l'uso in un blocco di commenti in testa
# al file (inglese, lingua sorgente): qui il blocco viene letto e tradotto riga
# per riga, cosi' --help segue la lingua come il resto del sistema.
nightos_usage() {
    local file="$1" from="$2" to="$3" line
    sed -n "${from},${to}p" "$file" | while IFS= read -r line; do
        line=${line#\#}
        line=${line# }
        if [ -n "$line" ]; then n_ "$line"; fi
        echo
    done
}

# nf_ FORMAT ARGS...: come printf, con il formato tradotto.
# I segnaposto (%s, %d) sono identici in tutte le lingue: la traduzione cambia
# solo il testo intorno.
nf_() {
    local fmt
    fmt=$(n_ "$1")
    shift
    printf "$fmt" "$@"
}

nightos_i18n_init
