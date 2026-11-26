# shellcheck shell=bash
# NightOS - copia di un binario nell'initramfs con le sue dipendenze
# ---------------------------------------------------------------------------
# Sorgente unica (installata da configure-rootfs.sh in
# /usr/local/lib/nightos/initramfs.sh): la usano la build
# (scripts/mk-initramfs.sh) e il comando live (nightos-mkinitramfs).
#
#   nightos_copy_with_libs BINARIO RADICE_DESTINAZIONE [RADICE_SORGENTE]
#
# RADICE_DESTINAZIONE e' l'albero in cui ricreare il percorso del binario,
# RADICE_SORGENTE l'albero a cui si riferisce quel percorso (vuoto = sistema in
# uso). Le librerie, interprete ELF compreso, si leggono sempre dal sistema
# (ldd), perche' sono le stesse che il binario usera'.
# ---------------------------------------------------------------------------

nightos_copy_with_libs() {
    local bin="$1" dest_root="$2" src_root="${3:-}" rel dest lib
    [ -x "$bin" ] || return 1
    rel="${bin#"$src_root"}"
    dest="$dest_root$rel"
    mkdir -p "$(dirname "$dest")"
    cp "$bin" "$dest"
    ldd "$bin" 2>/dev/null | awk '/=> \//{print $3} /^\t\/lib/{print $1}' \
        | while read -r lib; do
            [ -f "$lib" ] || continue
            mkdir -p "$dest_root$(dirname "$lib")"
            cp -n "$lib" "$dest_root$lib" 2>/dev/null || true
        done
    [ -x "$dest" ]
}
