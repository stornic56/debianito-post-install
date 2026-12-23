# shellcheck shell=bash
# modules/utils/lang.sh — Locale and language-package detection.
# Sourced by modules/utils.sh (aggregator); not executed directly.


# ----------------------------------
# Language helpers
# ----------------------------------
_detect_lang() {
    local sys_lang
    sys_lang=$(echo "${LANG:-en}" | cut -c1-2 | tr '[:upper:]' '[:lower:]')
    echo "$sys_lang"
}

_detect_lang_pkg() {
    local base="$1"
    local lang2
    lang2=$(_detect_lang)

    [ "$lang2" = "en" ] && echo "" && return

    # Defensive: LANG may be unset in minimal environments; do not trip set -u.
    local full="${LANG:-C}"
    full="${full%%.*}"
    local hyphenated_full
    hyphenated_full=$(echo "$full" | tr '[:upper:]' '[:lower:]' | tr '_' '-')
    local pkg

    pkg=$(apt-cache search "^${base}-${hyphenated_full}$" 2>/dev/null | awk 'NR==1{print $1}' || true)
    [ -z "$pkg" ] && pkg=$(apt-cache search "^${base}-${lang2}$" 2>/dev/null | awk 'NR==1{print $1}' || true)
    [ -z "$pkg" ] && pkg=$(apt-cache search "^${base}-all$" 2>/dev/null | awk 'NR==1{print $1}' || true)

    echo "$pkg"
}
