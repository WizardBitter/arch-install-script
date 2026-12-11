# shellcheck shell=bash
# Bootloader installation: systemd-boot (UEFI) or GRUB (UEFI or BIOS).

# Kernel parameters that unlock the encrypted root, if there is one.
crypt_cmdline() {
    [[ "$ENCRYPT" == "yes" ]] || return 0
    if uses_systemd_initramfs; then
        printf 'rd.luks.name=%s=%s' "$LUKS_UUID" "$CRYPT_NAME"
    else
        printf 'cryptdevice=UUID=%s:%s' "$LUKS_UUID" "$CRYPT_NAME"
    fi
}

# Full kernel command line for systemd-boot entries.
kernel_cmdline() {
    local parts=()
    local crypt
    crypt=$(crypt_cmdline)
    if [[ -n "$crypt" ]]; then
        parts+=("$crypt" "root=/dev/mapper/${CRYPT_NAME}")
    else
        parts+=("root=UUID=${ROOT_UUID}")
    fi
    parts+=(rw)
    [[ "$FILESYSTEM" == "btrfs" ]] && parts+=("rootflags=subvol=@")
    parts+=(loglevel=3 quiet)
    printf '%s' "${parts[*]}"
}

install_bootloader() {
    banner "$C_YELLOW" "Installing ${BOOTLOADER}"
    case $BOOTLOADER in
        systemd-boot) install_systemd_boot;;
        grub)         install_grub;;
    esac
}

install_systemd_boot() {
    in_chroot bootctl --esp-path=/boot install

    write_file /mnt/boot/loader/loader.conf <<EOF
default arch.conf
timeout 3
console-mode max
editor no
EOF

    # Older mkinitcpio configs have no 'microcode' hook; then the microcode
    # image must be loaded as a separate initrd.
    local ucode_line=""
    local ucode
    ucode=$(cpu_microcode)
    if [[ -n "$ucode" ]] && ! { (( DRY_RUN )) && [[ ! -f /mnt/etc/mkinitcpio.conf ]]; } \
        && ! grep -Eq '^HOOKS=.*\bmicrocode\b' /mnt/etc/mkinitcpio.conf; then
        ucode_line="initrd  /${ucode}.img"
    fi

    local options
    options=$(kernel_cmdline)
    write_file /mnt/boot/loader/entries/arch.conf <<EOF
title   Arch Linux (${KERNEL})
linux   /vmlinuz-${KERNEL}
${ucode_line:+${ucode_line}
}initrd  /initramfs-${KERNEL}.img
options ${options}
EOF

    if (( DRY_RUN )) || [[ -f "/mnt/boot/initramfs-${KERNEL}-fallback.img" ]]; then
        write_file /mnt/boot/loader/entries/arch-fallback.conf <<EOF
title   Arch Linux (${KERNEL}, fallback initramfs)
linux   /vmlinuz-${KERNEL}
${ucode_line:+${ucode_line}
}initrd  /initramfs-${KERNEL}-fallback.img
options ${options}
EOF
    fi
}

install_grub() {
    if is_uefi; then
        in_chroot grub-install --target=x86_64-efi --efi-directory=/boot --bootloader-id=GRUB
    else
        in_chroot grub-install --target=i386-pc "$DISK"
    fi

    local crypt
    crypt=$(crypt_cmdline)
    if [[ -n "$crypt" ]]; then
        # grub-mkconfig adds root= and rootflags= itself; only the unlock
        # parameter is needed.
        run sed -i "s|^GRUB_CMDLINE_LINUX=\"|GRUB_CMDLINE_LINUX=\"${crypt} |" /mnt/etc/default/grub
    fi

    if [[ "$GRUB_THEME" == "yes" ]]; then
        install_grub_theme
    fi
    in_chroot grub-mkconfig -o /boot/grub/grub.cfg
}

# Optional: if the download fails, GRUB keeps its default look.
install_grub_theme() {
    local repo=https://github.com/ChrisTitusTech/Top-5-Bootloader-Themes.git
    local tmp=/mnt/tmp/grub-themes
    local theme_dir=/boot/grub/themes/Vimix
    info "Installing the Vimix GRUB theme"
    if run git clone --depth 1 "$repo" "$tmp" \
        && { (( DRY_RUN )) || [[ -f "$tmp/themes/Vimix/theme.txt" ]]; }; then
        run mkdir -p "/mnt${theme_dir}"
        run cp -r "$tmp/themes/Vimix/." "/mnt${theme_dir}/"
        run sed -i '/^#\?GRUB_THEME=/d' /mnt/etc/default/grub
        echo "GRUB_THEME=\"${theme_dir}/theme.txt\"" | append_file /mnt/etc/default/grub
    else
        warn "Could not download the GRUB theme, keeping the default look."
    fi
    run rm -rf "$tmp"
}
