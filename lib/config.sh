# shellcheck shell=bash
# Install settings: defaults, loading/saving config files, and validation.
#
# Config files are plain KEY=value lines. They are parsed, never executed,
# and only the keys listed below are accepted.

CONFIG_KEYS=(
    DISK FILESYSTEM ENCRYPT BOOTLOADER KERNEL PROFILE GPU_DRIVER AUDIO SWAP
    USERNAME HOST_NAME TIMEZONE LOCALE KEYMAP MIRROR_COUNTRY EXTRA_PACKAGES GRUB_THEME
)
CRED_KEYS=(USER_PASSWORD ROOT_PASSWORD LUKS_PASSWORD)

FILESYSTEMS=(btrfs ext4)
BOOTLOADERS=(systemd-boot grub)
KERNELS=(linux linux-lts linux-zen linux-hardened)
GPU_DRIVERS=(auto open-source none)
AUDIO_OPTIONS=(pipewire none)
SWAP_OPTIONS=(zram none)

set_defaults() {
    DISK=""
    FILESYSTEM=btrfs
    ENCRYPT=no
    if is_uefi; then BOOTLOADER=systemd-boot; else BOOTLOADER=grub; fi
    KERNEL=linux
    PROFILE=minimal
    GPU_DRIVER=auto
    AUDIO=pipewire
    SWAP=zram
    USERNAME=""
    HOST_NAME=archlinux
    TIMEZONE=""
    LOCALE=en_US.UTF-8
    KEYMAP=us
    MIRROR_COUNTRY=""
    EXTRA_PACKAGES=""
    GRUB_THEME=no
    USER_PASSWORD=""
    ROOT_PASSWORD=""
    LUKS_PASSWORD=""
}

in_list() {
    local needle=$1; shift
    local item
    for item in "$@"; do
        [[ "$item" == "$needle" ]] && return 0
    done
    return 1
}

# load_config FILE KEY...   Reads KEY=value lines, accepting only the given keys.
load_config() {
    local file=$1; shift
    local allowed=("$@")
    local line key value n=0
    [[ -r "$file" ]] || die "Cannot read config file: $file"

    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        # trim surrounding whitespace
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [[ -z "$line" || "$line" == \#* ]] && continue

        if [[ ! "$line" =~ ^([A-Z_]+)=(.*)$ ]]; then
            die "$file line $n: expected KEY=value, got: $line"
        fi
        key=${BASH_REMATCH[1]}
        value=${BASH_REMATCH[2]}
        # "quoted" or 'quoted' values may contain spaces and '#'; an optional
        # comment may follow. Unquoted values end at ' #'.
        if [[ "$value" =~ ^\"([^\"]*)\"[[:space:]]*(#.*)?$ || "$value" =~ ^\'([^\']*)\'[[:space:]]*(#.*)?$ ]]; then
            value=${BASH_REMATCH[1]}
        elif [[ "$value" == \"* || "$value" == \'* ]]; then
            die "$file line $n: missing closing quote"
        else
            value=${value%%[[:space:]]#*}
            value="${value%"${value##*[![:space:]]}"}"
        fi
        in_list "$key" "${allowed[@]}" || die "$file line $n: unknown setting '$key'"
        printf -v "$key" '%s' "$value"
    done < "$file"
}

# Save the settings (never the passwords) so the install can be repeated.
save_config() {
    local file=$1 key
    {
        echo "# arch-install.sh configuration"
        echo "# Re-use with: ./arch-install.sh --config $(basename "$file")"
        echo "# Passwords are not stored here; put them in a separate --creds file."
        for key in "${CONFIG_KEYS[@]}"; do
            printf '%s="%s"\n' "$key" "${!key}"
        done
    } > "$file"
}

available_profiles() {
    local f
    for f in "${SCRIPT_DIR}"/profiles/*.sh; do
        basename "$f" .sh
    done
}

# Print every problem with the current settings, one per line.
# Prints nothing when the settings are complete and valid.
config_problems() {
    if [[ -z "$DISK" ]]; then
        echo "Disk: no disk selected"
    elif (( ! DRY_RUN )) && [[ ! -b "$DISK" ]]; then
        echo "Disk: $DISK is not a block device"
    fi
    in_list "$FILESYSTEM" "${FILESYSTEMS[@]}" || echo "Filesystem: '$FILESYSTEM' must be one of: ${FILESYSTEMS[*]}"
    in_list "$ENCRYPT" yes no || echo "Encryption: '$ENCRYPT' must be yes or no"
    if [[ "$ENCRYPT" == "yes" && -z "$LUKS_PASSWORD" ]]; then
        echo "Encryption: no disk encryption password set"
    fi
    if ! in_list "$BOOTLOADER" "${BOOTLOADERS[@]}"; then
        echo "Bootloader: '$BOOTLOADER' must be one of: ${BOOTLOADERS[*]}"
    elif [[ "$BOOTLOADER" == "systemd-boot" ]] && ! is_uefi; then
        echo "Bootloader: systemd-boot needs UEFI, but this machine booted in BIOS mode (use grub)"
    fi
    in_list "$KERNEL" "${KERNELS[@]}" || echo "Kernel: '$KERNEL' must be one of: ${KERNELS[*]}"
    # shellcheck disable=SC2207
    local profiles=($(available_profiles))
    in_list "$PROFILE" "${profiles[@]}" || echo "Profile: '$PROFILE' must be one of: ${profiles[*]}"
    in_list "$GPU_DRIVER" "${GPU_DRIVERS[@]}" || echo "Graphics driver: '$GPU_DRIVER' must be one of: ${GPU_DRIVERS[*]}"
    in_list "$AUDIO" "${AUDIO_OPTIONS[@]}" || echo "Audio: '$AUDIO' must be one of: ${AUDIO_OPTIONS[*]}"
    in_list "$SWAP" "${SWAP_OPTIONS[@]}" || echo "Swap: '$SWAP' must be one of: ${SWAP_OPTIONS[*]}"
    in_list "$GRUB_THEME" yes no || echo "GRUB theme: '$GRUB_THEME' must be yes or no"

    if [[ ! "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]]; then
        echo "User: '$USERNAME' is not a valid username (lowercase letters, digits, - and _)"
    fi
    [[ -n "$USER_PASSWORD" ]] || echo "User: no password set"
    if [[ ! "$HOST_NAME" =~ ^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$ ]]; then
        echo "Hostname: '$HOST_NAME' is not valid (letters, digits and -, up to 63 characters)"
    fi
    if [[ -z "$TIMEZONE" || ! -f "/usr/share/zoneinfo/$TIMEZONE" ]]; then
        echo "Timezone: '$TIMEZONE' is not a valid timezone"
    fi
    if [[ -f /usr/share/i18n/SUPPORTED ]] && ! grep -q "^${LOCALE//./\\.} " /usr/share/i18n/SUPPORTED; then
        echo "Locale: '$LOCALE' is not a supported locale"
    fi
    [[ "$KEYMAP" =~ ^[A-Za-z0-9_.-]+$ ]] || echo "Keyboard: '$KEYMAP' is not a valid keymap"
    if [[ -n "$MIRROR_COUNTRY" && ! "$MIRROR_COUNTRY" =~ ^[A-Za-z][A-Za-z\ ,]*$ ]]; then
        echo "Mirrors: '$MIRROR_COUNTRY' is not a valid country"
    fi
    if [[ -n "$EXTRA_PACKAGES" && ! "$EXTRA_PACKAGES" =~ ^[a-z0-9@._+\ -]+$ ]]; then
        echo "Extra packages: the list contains characters that are not valid in package names"
    fi
    return 0
}
