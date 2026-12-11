# shellcheck shell=bash
# The interactive part: one ask_* function per setting, and the summary menu
# that lets you review and change everything before anything is written.

profile_title() {
    # shellcheck disable=SC1090
    ( source "${SCRIPT_DIR}/profiles/$1.sh" && printf '%s' "$PROFILE_TITLE" )
}

# Keymaps whose console name differs from the X11/Wayland layout name
xkb_layout_for() {
    case $1 in
        uk) echo gb;;
        cf) echo ca;;
        et) echo ee;;
        fa) echo ir;;
        sg) echo ch;;
        *)  echo "${1%%-*}";;
    esac
}

detect_timezone() {
    local tz
    tz=$(curl -fsS --max-time 5 https://ipapi.co/timezone 2>/dev/null || true)
    if [[ -n "$tz" && -f "/usr/share/zoneinfo/$tz" ]]; then
        printf '%s' "$tz"
    fi
}

detect_country() {
    local cc
    cc=$(curl -4 -fsS --max-time 5 https://ifconfig.co/country-iso 2>/dev/null || true)
    if [[ "$cc" =~ ^[A-Z]{2}$ ]]; then
        printf '%s' "$cc"
    fi
}

# Lists the disks you can install to, as "path|size|model".
# The disk the live ISO was booted from is left out.
list_disks() {
    local boot_disk="" boot_src
    boot_src=$(findmnt -no SOURCE /run/archiso/bootmnt 2>/dev/null || true)
    if [[ -n "$boot_src" ]]; then
        boot_disk="/dev/$(lsblk -no PKNAME "$boot_src" 2>/dev/null | awk 'NR==1')"
    fi
    local name size model
    while read -r name size model; do
        [[ "$name" == "$boot_disk" ]] && continue
        printf '%s|%s|%s\n' "$name" "$size" "${model:-unknown}"
    done < <(lsblk -dpno NAME,SIZE,TYPE,MODEL 2>/dev/null | awk '$3=="disk"{m=""; for(i=4;i<=NF;i++) m=m (i>4?" ":"") $i; print $1, $2, m}')
}

disk_label() {
    [[ -z "$DISK" ]] && { echo "(not set)"; return; }
    local size
    size=$(lsblk -dno SIZE "$DISK" 2>/dev/null | awk 'NR==1' || true)
    echo "$DISK${size:+ ($size)}"
}

ask_disk() {
    local disks=() line
    while IFS= read -r line; do disks+=("$line"); done < <(list_disks)
    if (( ${#disks[@]} == 0 )); then
        warn "No disks found."
        pause
        return
    fi
    local labels=() d name size model
    for d in "${disks[@]}"; do
        IFS='|' read -r name size model <<< "$d"
        labels+=("$(printf '%-16s %8s  %s' "$name" "$size" "$model")")
    done
    echo "Select the disk to install on. ALL data on it will be erased."
    select_option "${labels[@]}"
    DISK=${disks[$SELECTED]%%|*}
}

ask_filesystem() {
    echo "Filesystem for the root partition (the boot partition is always FAT32):"
    local labels=("btrfs  (subvolumes, compression, snapshots)" "ext4   (simple and proven)")
    select_option -s "$(index_of "$FILESYSTEM" "${FILESYSTEMS[@]}")" "${labels[@]}"
    FILESYSTEM=${FILESYSTEMS[$SELECTED]}
}

ask_encryption() {
    if ask_yes_no "Encrypt the root partition with LUKS2? You will type a password at every boot." \
        "$( [[ $ENCRYPT == yes ]] && echo yes || echo no )"; then
        ENCRYPT=yes
        ask_password LUKS_PASSWORD "disk encryption password"
    else
        ENCRYPT=no
        LUKS_PASSWORD=""
    fi
}

ask_bootloader() {
    if ! is_uefi; then
        echo "This machine booted in BIOS (legacy) mode, so GRUB is the only option."
        BOOTLOADER=grub
        pause
        return
    fi
    echo "Bootloader:"
    local labels=("systemd-boot  (simple, fast, UEFI only)" "GRUB          (more features, themes)")
    select_option -s "$(index_of "$BOOTLOADER" "${BOOTLOADERS[@]}")" "${labels[@]}"
    BOOTLOADER=${BOOTLOADERS[$SELECTED]}
}

ask_kernel() {
    echo "Kernel:"
    local labels=("linux           (latest stable)" "linux-lts       (long-term support)"
                  "linux-zen       (tuned for desktops)" "linux-hardened  (security focused)")
    select_option -s "$(index_of "$KERNEL" "${KERNELS[@]}")" "${labels[@]}"
    KERNEL=${KERNELS[$SELECTED]}
}

ask_profile() {
    local profiles=() labels=() p
    while IFS= read -r p; do
        profiles+=("$p")
        labels+=("$(profile_title "$p")")
    done < <(available_profiles)
    echo "Desktop profile:"
    select_option -s "$(index_of "$PROFILE" "${profiles[@]}")" "${labels[@]}"
    PROFILE=${profiles[$SELECTED]}
}

ask_gpu() {
    echo "Graphics drivers:"
    local labels=("auto         (Intel/AMD: Mesa + Vulkan; NVIDIA: nvidia-open-dkms)"
                  "open-source  (Mesa only; NVIDIA cards use nouveau)"
                  "none         (install drivers yourself later)")
    select_option -s "$(index_of "$GPU_DRIVER" "${GPU_DRIVERS[@]}")" "${labels[@]}"
    GPU_DRIVER=${GPU_DRIVERS[$SELECTED]}
}

ask_audio() {
    echo "Audio server:"
    select_option -s "$(index_of "$AUDIO" "${AUDIO_OPTIONS[@]}")" "pipewire" "none"
    AUDIO=${AUDIO_OPTIONS[$SELECTED]}
}

ask_swap() {
    echo "Swap:"
    select_option -s "$(index_of "$SWAP" "${SWAP_OPTIONS[@]}")" \
        "zram  (compressed swap in RAM, no disk space used)" "none"
    SWAP=${SWAP_OPTIONS[$SELECTED]}
}

ask_user() {
    local name
    while true; do
        read -r -p "Username: " name
        [[ "$name" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] && break
        echo "Use lowercase letters, digits, '-' and '_', starting with a letter or '_'."
    done
    USERNAME=$name
    ask_password USER_PASSWORD "password for ${USERNAME}"
}

ask_root_password() {
    if ask_yes_no "Set a root password? If not, the root account stays locked and you use sudo." no; then
        ask_password ROOT_PASSWORD "root password"
    else
        ROOT_PASSWORD=""
    fi
}

ask_hostname() {
    local name
    while true; do
        read -r -p "Hostname (computer name) [${HOST_NAME}]: " name
        name=${name:-$HOST_NAME}
        [[ "$name" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]] && break
        echo "Use letters, digits and '-' (not at the start or end), up to 63 characters."
    done
    HOST_NAME=$name
}

ask_timezone() {
    local detected tz
    detected=$(detect_timezone)
    if [[ -n "$detected" && "$detected" != "$TIMEZONE" ]]; then
        if ask_yes_no "Detected timezone: $detected. Use it?"; then
            TIMEZONE=$detected
            return
        fi
    fi
    while true; do
        read -r -p "Timezone, e.g. Europe/London [${TIMEZONE:-UTC}]: " tz
        tz=${tz:-${TIMEZONE:-UTC}}
        [[ -f "/usr/share/zoneinfo/$tz" ]] && break
        echo "'$tz' is not a timezone. See the folders in /usr/share/zoneinfo."
    done
    TIMEZONE=$tz
}

ask_locale() {
    local common=(en_US.UTF-8 en_GB.UTF-8 de_DE.UTF-8 es_ES.UTF-8 fr_FR.UTF-8 it_IT.UTF-8
                  nl_NL.UTF-8 pl_PL.UTF-8 pt_BR.UTF-8 ru_RU.UTF-8 sv_SE.UTF-8 "Other...")
    echo "System language (locale):"
    select_option -s "$(index_of "$LOCALE" "${common[@]}")" "${common[@]}"
    if [[ "${common[$SELECTED]}" != "Other..." ]]; then
        LOCALE=${common[$SELECTED]}
        return
    fi
    local loc
    while true; do
        read -r -p "Locale, e.g. nb_NO.UTF-8: " loc
        if [[ -n "$loc" ]] && { [[ ! -f /usr/share/i18n/SUPPORTED ]] || grep -q "^${loc//./\\.} " /usr/share/i18n/SUPPORTED; }; then
            break
        fi
        echo "'$loc' is not a supported locale. See /usr/share/i18n/SUPPORTED."
    done
    LOCALE=$loc
}

ask_keymap() {
    local maps=(us uk de fr es it pl ru se no dk "fi" nl cz hu pt-latin1 br-abnt2 ca cf sg ua "Other...")
    echo "Keyboard layout:"
    select_option -s "$(index_of "$KEYMAP" "${maps[@]}")" "${maps[@]}"
    if [[ "${maps[$SELECTED]}" != "Other..." ]]; then
        KEYMAP=${maps[$SELECTED]}
    else
        local km
        while true; do
            read -r -p "Console keymap name (see 'localectl list-keymaps'): " km
            if [[ -n "$km" ]] && { ! command -v localectl >/dev/null || localectl list-keymaps 2>/dev/null | grep -qx "$km"; }; then
                break
            fi
            echo "'$km' is not a known keymap."
        done
        KEYMAP=$km
    fi
    # Switch the live console too, so the passwords you type next match
    (( DRY_RUN )) || loadkeys "$KEYMAP" 2>/dev/null || true
}

ask_mirrors() {
    local detected cc
    detected=$(detect_country)
    echo "Download mirrors are picked by speed. Limit them to a country?"
    local labels=("Worldwide (fastest found)")
    [[ -n "$detected" ]] && labels+=("$detected (detected)")
    labels+=("Type a country...")
    select_option "${labels[@]}"
    case ${labels[$SELECTED]} in
        Worldwide*) MIRROR_COUNTRY="";;
        Type*)
            read -r -p "Country name or code (e.g. US, Germany): " cc
            MIRROR_COUNTRY=$cc
            ;;
        *) MIRROR_COUNTRY=$detected;;
    esac
}

ask_extra_packages() {
    echo "Extra packages to install, separated by spaces (leave empty for none)."
    read -r -e -i "$EXTRA_PACKAGES" -p "> " EXTRA_PACKAGES
}

ask_grub_theme() {
    if ask_yes_no "Install the Vimix GRUB theme (downloaded from GitHub)?" "$GRUB_THEME"; then
        GRUB_THEME=yes
    else
        GRUB_THEME=no
    fi
}

ask_save_config() {
    local file
    read -r -e -i "${PWD}/install.conf" -p "Save settings to: " file
    [[ -n "$file" ]] || return
    save_config "$file"
    info "Saved to $file (passwords are not saved)."
    pause
}

password_label() { [[ -n "$1" ]] && echo "set" || echo "${2:-not set}"; }

menu_row() { printf '%-22s %s' "$1" "$2"; }

# The summary menu. Returns once the settings are valid and you chose Install.
main_menu() {
    local selected=0
    while true; do
        clear
        logo
        echo "Review the settings below. Nothing is written to disk until you choose Install."
        echo "Boot mode: ${BOOT_MODE^^}"
        echo

        local enc_label="no"
        [[ "$ENCRYPT" == "yes" ]] && enc_label="yes (LUKS2, password $(password_label "$LUKS_PASSWORD"))"
        local theme_label="$GRUB_THEME"
        [[ "$BOOTLOADER" != "grub" ]] && theme_label="(GRUB only)"

        local labels=(
            "$(menu_row "Disk" "$(disk_label)")"
            "$(menu_row "Filesystem" "$FILESYSTEM")"
            "$(menu_row "Encryption" "$enc_label")"
            "$(menu_row "Bootloader" "$BOOTLOADER")"
            "$(menu_row "Kernel" "$KERNEL")"
            "$(menu_row "Profile" "$(profile_title "$PROFILE" 2>/dev/null || echo "$PROFILE")")"
            "$(menu_row "Graphics drivers" "$GPU_DRIVER")"
            "$(menu_row "Audio" "$AUDIO")"
            "$(menu_row "Swap" "$SWAP")"
            "$(menu_row "User" "${USERNAME:-(not set)} (password $(password_label "$USER_PASSWORD"))")"
            "$(menu_row "Root password" "$(password_label "$ROOT_PASSWORD" "locked")")"
            "$(menu_row "Hostname" "$HOST_NAME")"
            "$(menu_row "Timezone" "${TIMEZONE:-(not set)}")"
            "$(menu_row "Locale" "$LOCALE")"
            "$(menu_row "Keyboard" "$KEYMAP")"
            "$(menu_row "Mirrors" "${MIRROR_COUNTRY:-worldwide}")"
            "$(menu_row "Extra packages" "${EXTRA_PACKAGES:-(none)}")"
            "$(menu_row "GRUB theme" "$theme_label")"
            ""
            "Install"
            "Save settings to a file"
            "Abort"
        )
        local actions=(
            ask_disk ask_filesystem ask_encryption ask_bootloader ask_kernel ask_profile
            ask_gpu ask_audio ask_swap ask_user ask_root_password ask_hostname
            ask_timezone ask_locale ask_keymap ask_mirrors ask_extra_packages ask_grub_theme
            none install ask_save_config abort
        )

        select_option -s "$selected" "${labels[@]}"
        selected=$SELECTED
        local action=${actions[$selected]}
        echo

        case $action in
            none) ;;
            abort)
                echo "Aborted. Nothing was changed."
                exit 0
                ;;
            install)
                local problems
                problems=$(config_problems)
                if [[ -z "$problems" ]]; then
                    return 0
                fi
                echo "${C_RED}${C_BOLD}Please fix these settings first:${C_RESET}"
                printf '  - %s\n' "${problems//$'\n'/$'\n'  - }"
                pause
                ;;
            ask_grub_theme)
                if [[ "$BOOTLOADER" == "grub" ]]; then
                    ask_grub_theme
                fi
                ;;
            *)
                "$action"
                ;;
        esac
    done
}

# Last chance before the disk is wiped.
confirm_install() {
    (( SILENT )) && return 0
    clear
    logo
    echo "${C_RED}${C_BOLD}"
    echo "-------------------------------------------------------------------------------------"
    echo "    Whoa there, hold your horses!"
    echo "    Everything on ${DISK} is about to be erased, and once it's gone, it's gone."
    echo "    BACK UP YOUR STUFF BEFORE YOU GO ANY FURTHER!"
    echo "-------------------------------------------------------------------------------------"
    echo "${C_RESET}"
    lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS "$DISK" 2>/dev/null || true
    echo
    local answer
    read -r -p "Type YES (in capitals) to erase ${DISK} and install: " answer
    [[ "$answer" == "YES" ]] || { echo "Aborted. Nothing was changed."; exit 1; }
}
