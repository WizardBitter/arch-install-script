# shellcheck shell=bash
# Partitioning, encryption, formatting and mounting.
#
# Layout (GPT):
#   UEFI: 1 = EFI system partition (1 GiB, FAT32, /boot)   2 = root
#   BIOS: 1 = BIOS boot (1 MiB, for GRUB)  2 = /boot (1 GiB, FAT32)  3 = root
#
# btrfs subvolumes (same names archinstall and the Arch wiki use):
#   @ -> /   @home -> /home   @log -> /var/log
#   @pkg -> /var/cache/pacman/pkg   @snapshots -> /.snapshots

BTRFS_SUBVOLUMES=("@:/" "@home:/home" "@log:/var/log" "@pkg:/var/cache/pacman/pkg" "@snapshots:/.snapshots")
BTRFS_MOUNT_OPTIONS="noatime,compress=zstd"
CRYPT_NAME=cryptroot

# The kernel puts a 'p' before the partition number when the disk name ends
# in a digit (nvme0n1p2, mmcblk0p2, loop0p2) but not otherwise (sda2, vda2).
partition_path() {
    local disk=$1 number=$2
    if [[ "$disk" =~ [0-9]$ ]]; then
        echo "${disk}p${number}"
    else
        echo "${disk}${number}"
    fi
}

# Everything on DISK (the disk, its partitions and anything stacked on them,
# such as LUKS, LVM or RAID), deepest first, as "path type" lines.
disk_tree_deepest_first() {
    { lsblk -nrpo NAME,TYPE "$DISK" 2>/dev/null || true; } | tac | awk '!seen[$1]++'
}

# Is this device mounted anywhere or used as swap?
device_in_use() {
    local dev=$1
    findmnt -rn -S "$dev" >/dev/null 2>&1 && return 0
    swapon --show=NAME --noheadings 2>/dev/null | grep -qxF "$dev" && return 0
    return 1
}

# Free everything on DISK so its partition table can be replaced: unmount it,
# turn off swap on it, and close any LUKS, LVM or RAID devices on it. Old
# installs (and the live ISO, which turns on LVM and RAID it finds) often
# leave something like this behind.
release_disk() {
    info "Making sure nothing on ${DISK} is in use"
    if (( DRY_RUN )); then
        run umount -R /mnt
        info "(dry run) Would also unmount, turn off swap and close LUKS/LVM/RAID devices on ${DISK}"
        return 0
    fi

    umount -R /mnt 2>/dev/null || true

    # Turn off LVM volume groups that live on this disk
    if command -v pvs >/dev/null; then
        local part vg
        while read -r part _; do
            vg=$(pvs --noheadings -o vg_name "$part" 2>/dev/null | awk 'NR==1{print $1}' || true)
            if [[ -n "$vg" ]]; then
                info "Deactivating LVM volume group ${vg}"
                vgchange -an "$vg" >/dev/null 2>&1 || warn "Could not deactivate volume group ${vg}"
            fi
        done < <({ lsblk -nrpo NAME,TYPE "$DISK" 2>/dev/null || true; } | awk '$2=="part"')
    fi

    local name type target
    while read -r name type; do
        # Unmount every place it is mounted (deepest mount first)
        while IFS= read -r target; do
            [[ -n "$target" ]] || continue
            target=$(printf '%b' "$target")   # findmnt escapes spaces as \x20
            info "Unmounting ${target} (${name})"
            # No lazy unmount: it would hide the mount while the disk stays busy
            umount -R "$target" 2>/dev/null || warn "Could not unmount ${target} (something is using it)"
        done < <({ findmnt -rn -o TARGET -S "$name" 2>/dev/null || true; } | sort -r)

        if swapon --show=NAME --noheadings 2>/dev/null | grep -qxF "$name"; then
            info "Turning off swap on ${name}"
            swapoff "$name" || warn "Could not turn off swap on ${name}"
        fi

        [[ "$name" == "$DISK" ]] && continue
        case $type in
            crypt)
                info "Closing encrypted volume ${name}"
                cryptsetup close "${name##*/}" 2>/dev/null || warn "Could not close ${name}"
                ;;
            lvm|dm)
                info "Removing device-mapper device ${name}"
                dmsetup remove "${name##*/}" 2>/dev/null || warn "Could not remove ${name}"
                ;;
            raid*)
                info "Stopping RAID array ${name}"
                mdadm --stop "$name" 2>/dev/null || warn "Could not stop ${name}"
                ;;
        esac
    done < <(disk_tree_deepest_first)
}

# Stop BEFORE erasing anything if part of the disk is still in use.
check_disk_free() {
    (( DRY_RUN )) && return 0
    local busy=() name type
    while read -r name type; do
        if [[ "$name" != "$DISK" && "$type" != "part" ]]; then
            busy+=("${name} (${type} device)")
        elif device_in_use "$name"; then
            busy+=("${name} (mounted or used as swap)")
        fi
    done < <(lsblk -nrpo NAME,TYPE "$DISK" 2>/dev/null || true)

    if (( ${#busy[@]} )); then
        printf '  - %s\n' "${busy[@]}" >&2
        die "Parts of ${DISK} are still in use and could not be released (listed above).
Nothing has been erased. Reboot the live ISO and run the script again;
if it happens again, run 'lsblk ${DISK}' to see what is using the disk."
    fi
}

# Tell the kernel about the new partitions and wait until they exist.
reread_partitions() {
    if (( DRY_RUN )); then
        run partprobe "$DISK"
        return 0
    fi
    local attempt output=""
    for attempt in 1 2 3 4 5; do
        if output=$(partprobe "$DISK" 2>&1) || output=$(partx -u "$DISK" 2>&1); then
            break
        fi
        sleep 1
    done
    udevadm settle 2>/dev/null || true

    for attempt in $(seq 1 20); do
        [[ -b "$BOOT_PART" && -b "$ROOT_PART" ]] && return 0
        sleep 0.5
    done
    [[ -n "$output" ]] && printf '%s\n' "$output" >&2
    die "The new partitions on ${DISK} did not appear (${BOOT_PART}, ${ROOT_PART}).
The kernel is still using the old partition table. Reboot the live ISO and run the script again."
}

partition_disk() {
    banner "$C_CYAN" "Partitioning ${DISK}"
    release_disk
    check_disk_free

    # Erase old filesystem, LUKS, LVM and RAID signatures first, so nothing on
    # the old partitions can be found and switched on again.
    local part
    while read -r part _; do
        run wipefs -af "$part"
    done < <({ lsblk -nrpo NAME,TYPE "$DISK" 2>/dev/null || true; } | awk '$2=="part"')
    run wipefs -af "$DISK"
    run sgdisk -Z "$DISK"
    run sgdisk -a 2048 -o "$DISK"

    if is_uefi; then
        BOOT_PART=$(partition_path "$DISK" 1)
        ROOT_PART=$(partition_path "$DISK" 2)
        run sgdisk -n 1::+1GiB --typecode=1:ef00 --change-name=1:EFIBOOT "$DISK"
        run sgdisk -n 2::-0    --typecode=2:8300 --change-name=2:ROOT    "$DISK"
    else
        BOOT_PART=$(partition_path "$DISK" 2)
        ROOT_PART=$(partition_path "$DISK" 3)
        run sgdisk -n 1::+1M   --typecode=1:ef02 --change-name=1:BIOSBOOT "$DISK"
        run sgdisk -n 2::+1GiB --typecode=2:ef00 --change-name=2:EFIBOOT  "$DISK"
        run sgdisk -n 3::-0    --typecode=3:8300 --change-name=3:ROOT     "$DISK"
        run sgdisk -A 1:set:2 "$DISK"   # legacy BIOS bootable flag (some firmware needs one)
    fi
    reread_partitions
}

format_and_mount() {
    banner "$C_BLUE" "Creating filesystems"

    run mkfs.fat -F32 -n EFIBOOT "$BOOT_PART"

    ROOT_DEVICE=$ROOT_PART
    LUKS_UUID=""
    if [[ "$ENCRYPT" == "yes" ]]; then
        info "Encrypting ${ROOT_PART} with LUKS2"
        run_with_input "$LUKS_PASSWORD" cryptsetup -q --type luks2 luksFormat "$ROOT_PART" -
        run_with_input "$LUKS_PASSWORD" cryptsetup open --key-file - "$ROOT_PART" "$CRYPT_NAME"
        ROOT_DEVICE=/dev/mapper/$CRYPT_NAME
        LUKS_UUID=$(uuid_of "$ROOT_PART")
    fi

    if [[ "$FILESYSTEM" == "btrfs" ]]; then
        run mkfs.btrfs -f -L ROOT "$ROOT_DEVICE"
        run mount "$ROOT_DEVICE" /mnt
        local entry name
        for entry in "${BTRFS_SUBVOLUMES[@]}"; do
            name=${entry%%:*}
            run btrfs subvolume create "/mnt/${name}"
        done
        run umount /mnt

        local mountpoint
        for entry in "${BTRFS_SUBVOLUMES[@]}"; do
            name=${entry%%:*}
            mountpoint=${entry#*:}
            run mkdir -p "/mnt${mountpoint%/}"
            run mount -o "${BTRFS_MOUNT_OPTIONS},subvol=${name}" "$ROOT_DEVICE" "/mnt${mountpoint%/}"
        done
    else
        run mkfs.ext4 -F -L ROOT "$ROOT_DEVICE"
        run mount "$ROOT_DEVICE" /mnt
    fi

    run mkdir -p /mnt/boot
    # fmask/dmask keep the boot loader's random seed file private
    run mount -o fmask=0077,dmask=0077 "$BOOT_PART" /mnt/boot

    if (( ! DRY_RUN )); then
        mountpoint -q /mnt || die "Failed to mount ${ROOT_DEVICE} on /mnt."
        mountpoint -q /mnt/boot || die "Failed to mount ${BOOT_PART} on /mnt/boot."
    fi
    ROOT_UUID=$(uuid_of "$ROOT_DEVICE")
}
