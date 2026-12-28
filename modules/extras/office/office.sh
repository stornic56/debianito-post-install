#!/usr/bin/env bash
# office.sh — Office & Productivity (OnlyOffice via extrepo, LibreOffice backports)
# License GPL v3

# ── OnlyOffice ──
_enable_onlyoffice_repo() {
    _enable_extrepo onlyoffice-desktopeditors "OnlyOffice"
}

install_onlyoffice() {
    local ver
    ver=$(apt-cache policy onlyoffice-desktopeditors 2>/dev/null | awk 'NR==3 {print $2; exit}')

    if _confirm "Install: OnlyOffice" "Install OnlyOffice Desktop Editors
Repository: download.onlyoffice.com
Version:    ${ver:-unknown}"; then
        _enable_onlyoffice_repo
        _run_cmd "OnlyOffice" "sudo DEBIAN_FRONTEND=noninteractive apt install -y onlyoffice-desktopeditors" "Installing OnlyOffice..." || echo -e "${RED}OnlyOffice servers are currently slow or down. Please try again later.${NC}"
        echo -e "${GREEN}OnlyOffice installed.${NC}"
    fi
}

# ── Joplin (extrepo, solo Debian 12+) ──
install_joplin() {
    if [ "$DEBIAN_VERSION" != "12" ] && [ "$DEBIAN_VERSION" != "13" ]; then
        _msg "Joplin" "Joplin via extrepo is only available on\nDebian 12 (Bookworm) and 13 (Trixie)." 10 60
        return 1
    fi
    _enable_extrepo joplin "Joplin" || return 1
    if ! is_installed "joplin"; then
        _run_cmd "Joplin" "sudo apt install -y joplin" "Installing Joplin..."
        echo -e "${GREEN}Joplin installed.${NC}"
    else
        echo "Joplin already installed."
    fi
}

# ── LibreOffice (stable, or backports when the release still has them) ──
install_libreoffice() {
    if ! _debian_at_least 12; then
        _msg "LibreOffice" "LibreOffice instalation requires Debian 12 or newer."
        return
    fi

    local lang_pkg
    lang_pkg=$(_detect_lang_pkg "libreoffice-l10n")

    local ver
    ver=$(_get_pkg_version "libreoffice")
    local bpo_ver=""
    if backports_supported && [ "$(is_backports_enabled)" = "true" ]; then
        bpo_ver=$(_get_backports_version "libreoffice")
    fi

    local msg="Install LibreOffice?\n\n"
    msg+="  Stable:    ${ver:-unknown}\n"
    if [ -n "$bpo_ver" ]; then
        msg+="  Backports: ${bpo_ver}\n"
    fi
    [ -n "$lang_pkg" ] && msg+="  Language:  ${lang_pkg}\n"

    if _confirm "LibreOffice" "$msg"; then
        local pkgs="libreoffice${lang_pkg:+ $lang_pkg}"
        if [ -n "$bpo_ver" ]; then
            _run_cmd "LibreOffice" "sudo apt install -y -t ${DEBIAN_CODENAME}-backports $pkgs" \
                "Installing LibreOffice from backports..."
        else
            _run_cmd "LibreOffice" "sudo apt install -y $pkgs" \
                "Installing LibreOffice from stable..."
        fi
        echo -e "${GREEN}LibreOffice installed.${NC}"
    fi
}

_cat_office() {
    local headless=false
    _is_headless && headless=true
    local -a items=()
    local lo_label=""
    if ! $headless; then
        backports_supported && lo_label=" (Backports)"
        items+=(
            "onlyoffice" "OnlyOffice Desktop Editors (extrepo)" OFF
            "libreoffice" "LibreOffice${lo_label}" OFF
        )
        if [ "$DEBIAN_VERSION" = "12" ] || [ "$DEBIAN_VERSION" = "13" ]; then
            items+=(
                "joplin" "Joplin note-taking (extrepo)" OFF
            )
        fi
    fi

    local item_count=${#items[@]}
    local lista_alto=$((item_count > TUI_ALTO_LISTA ? TUI_ALTO_LISTA : item_count))
    local choices
    choices=$(
        _checklist "Office & Productivity" "Check [*] the packages you want installed/updated on your system.\n" $TUI_ALTO $TUI_ANCHO $lista_alto \
            "${items[@]}"
    )

    [ -z "$choices" ] && return
    local cleaned
    cleaned=$(echo "$choices" | tr -d '"')

    # BH-004: Convert to array to avoid word splitting and injection.
    local -a _pkgs=()
    while IFS= read -r _pkg; do
        [ -n "$_pkg" ] && _pkgs+=("$_pkg")
    done < <(echo "$cleaned" | tr ' ' '\n')

    # Pre-apply summary: confirm the selection once,
    # before any apt transaction starts.
    _confirm_install_list "Office & Productivity" "${_pkgs[@]}" || return
    for pkg in "${_pkgs[@]}"; do
        case $pkg in
        onlyoffice) install_onlyoffice ;;
        libreoffice) install_libreoffice ;;
        joplin) install_joplin ;;
        esac
    done

    # Release the per-package prompt suppression.
    _SELECTION_CONFIRMED=0
}
