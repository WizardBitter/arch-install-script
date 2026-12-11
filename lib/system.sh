# shellcheck shell=bash
# Installing and configuring the new system. Everything is done from outside
# with arch-chroot per command, or by writing files under /mnt directly, so no
# large heredoc runs inside the chroot.

# Prepare the live ISO: clock, keyring, mirrors, pacman settings.
prepare_live_environment() {
    banner "$C_YELLOW" "Preparing the live environment"
    run timedatectl set-ntp true
    run sed -i 's/^#ParallelDownloads/ParallelDownloads/' /etc/pacman.conf
    # multilib is needed to check lib32 packages before installing
    run sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
    run pacman -Sy --noconfirm --needed archlinux-keyring

    local args=(--age 48 --fastest 10 --latest 20 --protocol https --sort rate --save /etc/pacman.d/mirrorlist)
    [[ -n "$MIRROR_COUNTRY" ]] && args+=(--country "$MIRROR_COUNTRY")
    info "Ranking mirrors${MIRROR_COUNTRY:+ in ${MIRROR_COUNTRY}}..."
    run cp /etc/pacman.d/mirrorlist /etc/pacman.d/mirrorlist.backup
    if ! run reflector "${args[@]}"; then
        warn "reflector failed, keeping the original mirror list."
        run cp /etc/pacman.d/mirrorlist.backup /etc/pacman.d/mirrorlist
    fi
    run pacman -Sy
}

# Make sure every package the user typed exists, before the disk is touched.
check_extra_packages() {
    [[ -n "$EXTRA_PACKAGES" ]] || return 0
    if (( DRY_RUN )) && ! command -v pacman >/dev/null; then
        warn "Dry run: pacman not available, not checking extra packages."
        return 0
    fi
    local pkg missing=()
    for pkg in $EXTRA_PACKAGES; do
        pacman -Si "$pkg" >/dev/null 2>&1 || pacman -Sg "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
    done
    if (( ${#missing[@]} )); then
        die "These extra packages do not exist: ${missing[*]}. Nothing was changed on disk."
    fi
}

cpu_microcode() {
    if grep -q GenuineIntel /proc/cpuinfo; then
        echo intel-ucode
    elif grep -q AuthenticAMD /proc/cpuinfo; then
        echo amd-ucode
    fi
}

install_base() {
    banner "$C_CYAN" "Installing the base system"
    local pkgs=(base base-devel "$KERNEL" "${KERNEL}-headers" linux-firmware
                sudo vim nano networkmanager git man-db man-pages)
    local ucode
    ucode=$(cpu_microcode)
    [[ -n "$ucode" ]] && pkgs+=("$ucode")
    is_uefi && pkgs+=(efibootmgr)
    [[ "$BOOTLOADER" == "grub" ]] && pkgs+=(grub)
    [[ "$FILESYSTEM" == "btrfs" ]] && pkgs+=(btrfs-progs)
    [[ "$ENCRYPT" == "yes" ]] && pkgs+=(cryptsetup)
    [[ "$SWAP" == "zram" ]] && pkgs+=(zram-generator)

    if ! run pacstrap -K /mnt "${pkgs[@]}" --noconfirm --needed; then
        warn "pacstrap failed. Refreshing the mirror list and trying once more..."
        run reflector --latest 10 --protocol https --sort rate --save /etc/pacman.d/mirrorlist || true
        run pacstrap -K /mnt "${pkgs[@]}" --noconfirm --needed \
            || die "Installing the base system failed. Check your internet connection."
    fi

    run cp /etc/pacman.d/mirrorlist /mnt/etc/pacman.d/mirrorlist
    info "Generating /etc/fstab"
    if (( DRY_RUN )); then
        run genfstab -U /mnt
    else
        genfstab -U /mnt >> /mnt/etc/fstab
        cat /mnt/etc/fstab
    fi
}

configure_pacman() {
    banner "$C_YELLOW" "Configuring pacman"
    local conf=/mnt/etc/pacman.conf
    run sed -i 's/^#ParallelDownloads/ParallelDownloads/' "$conf"
    run sed -i 's/^#Color$/Color\nILoveCandy/' "$conf"
    run sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' "$conf"
    in_chroot pacman -Sy --noconfirm
    # Build packages (e.g. from the AUR) with every CPU core
    run sed -i "s/^#\?MAKEFLAGS=.*/MAKEFLAGS=\"-j\$(nproc)\"/" /mnt/etc/makepkg.conf
}

configure_system() {
    banner "$C_GREEN" "Language, time, keyboard and hostname"

    # Locale: find the charset for the chosen locale in the supported list
    local charset=""
    if [[ -f /usr/share/i18n/SUPPORTED ]]; then
        charset=$(grep -m1 "^${LOCALE//./\\.} " /usr/share/i18n/SUPPORTED | awk '{print $2}' || true)
    fi
    [[ -n "$charset" ]] || charset=UTF-8
    echo "${LOCALE} ${charset}" | append_file /mnt/etc/locale.gen
    in_chroot locale-gen
    echo "LANG=${LOCALE}" | write_file /mnt/etc/locale.conf

    # Time
    run ln -sf "/usr/share/zoneinfo/${TIMEZONE}" /mnt/etc/localtime
    in_chroot hwclock --systohc || warn "Could not set the hardware clock."

    # Keyboard for the console and for X11/Wayland
    write_file /mnt/etc/vconsole.conf <<EOF
KEYMAP=${KEYMAP}
XKBLAYOUT=$(xkb_layout_for "$KEYMAP")
EOF

    # Hostname
    echo "$HOST_NAME" | write_file /mnt/etc/hostname
    write_file /mnt/etc/hosts <<EOF
127.0.0.1   localhost
::1         localhost
127.0.1.1   ${HOST_NAME}.localdomain ${HOST_NAME}
EOF

    if [[ "$SWAP" == "zram" ]]; then
        write_file /mnt/etc/systemd/zram-generator.conf <<'EOF'
[zram0]
zram-size = min(ram / 2, 8192)
compression-algorithm = zstd
EOF
    fi
}

# Packages for the detected graphics hardware.
gpu_packages() {
    [[ "$GPU_DRIVER" == "none" ]] && return 0
    if ! command -v lspci >/dev/null; then
        warn "lspci not found, skipping graphics driver detection." >&2
        return 0
    fi
    local gpus
    gpus=$(lspci | grep -E "VGA|3D|Display" || true)
    local pkgs=()
    if grep -q "Intel" <<< "$gpus"; then
        pkgs+=(mesa lib32-mesa vulkan-intel lib32-vulkan-intel intel-media-driver libva-intel-driver)
    fi
    if grep -Eq "AMD|ATI|Radeon" <<< "$gpus"; then
        pkgs+=(mesa lib32-mesa vulkan-radeon lib32-vulkan-radeon)
    fi
    if grep -Eq "NVIDIA|GeForce" <<< "$gpus"; then
        if [[ "$GPU_DRIVER" == "auto" ]]; then
            pkgs+=(nvidia-open-dkms nvidia-utils lib32-nvidia-utils)
        else
            pkgs+=(mesa lib32-mesa vulkan-nouveau)
        fi
    fi
    (( ${#pkgs[@]} )) && printf '%s\n' "${pkgs[@]}" | sort -u
    return 0
}

install_packages() {
    banner "$C_MAGENTA" "Installing $(profile_title "$PROFILE"), drivers and extras"
    # shellcheck disable=SC1090
    source "${SCRIPT_DIR}/profiles/${PROFILE}.sh"

    local pkgs=("${PROFILE_PACKAGES[@]}")
    if [[ "$AUDIO" == "pipewire" ]]; then
        pkgs+=(pipewire pipewire-alsa pipewire-pulse pipewire-jack wireplumber)
    fi
    local p
    while IFS= read -r p; do
        [[ -n "$p" ]] && pkgs+=("$p")
    done < <(gpu_packages)
    # shellcheck disable=SC2206
    [[ -n "$EXTRA_PACKAGES" ]] && pkgs+=($EXTRA_PACKAGES)

    if (( ${#pkgs[@]} )); then
        in_chroot pacman -S --noconfirm --needed "${pkgs[@]}"
    fi
}

setup_users() {
    banner "$C_BLUE" "Creating user ${USERNAME}"
    in_chroot useradd -m -G wheel -s /bin/bash "$USERNAME"
    # Passwords go in on stdin, so no shell ever interprets them
    run_with_input "${USERNAME}:${USER_PASSWORD}" arch-chroot /mnt chpasswd
    if [[ -n "$ROOT_PASSWORD" ]]; then
        run_with_input "root:${ROOT_PASSWORD}" arch-chroot /mnt chpasswd
    else
        in_chroot passwd -l root
    fi
    echo '%wheel ALL=(ALL:ALL) ALL' | write_file /mnt/etc/sudoers.d/10-wheel
    run chmod 440 /mnt/etc/sudoers.d/10-wheel
    in_chroot visudo -cf /etc/sudoers.d/10-wheel
}

# True when the new system uses the systemd-based initramfs (the default).
uses_systemd_initramfs() {
    if (( DRY_RUN )) && [[ ! -f /mnt/etc/mkinitcpio.conf ]]; then
        return 0
    fi
    grep -Eq '^HOOKS=.*\bsystemd\b' /mnt/etc/mkinitcpio.conf
}

configure_initramfs() {
    banner "$C_YELLOW" "Building the initramfs"
    if [[ "$ENCRYPT" == "yes" ]]; then
        if uses_systemd_initramfs; then
            run sed -i '/^HOOKS=/ s/\bfilesystems\b/sd-encrypt filesystems/' /mnt/etc/mkinitcpio.conf
        else
            run sed -i '/^HOOKS=/ s/\bfilesystems\b/encrypt filesystems/' /mnt/etc/mkinitcpio.conf
        fi
    fi
    in_chroot mkinitcpio -P
}

enable_services() {
    banner "$C_BLUE" "Enabling services"
    # shellcheck disable=SC1090
    source "${SCRIPT_DIR}/profiles/${PROFILE}.sh"
    local services=(NetworkManager.service systemd-timesyncd.service fstrim.timer)
    [[ "$BOOTLOADER" == "systemd-boot" ]] && services+=(systemd-boot-update.service)
    services+=("${PROFILE_SERVICES[@]}")
    run systemctl --root=/mnt enable "${services[@]}"
}

# Copy the log and the settings used into the new system.
save_install_record() {
    run mkdir -p /mnt/var/log/archsetup
    if (( DRY_RUN )); then
        run save_config /mnt/var/log/archsetup/install.conf
    else
        save_config /mnt/var/log/archsetup/install.conf
        cp "$LOG_FILE" /mnt/var/log/archsetup/install.log || true
    fi
}
