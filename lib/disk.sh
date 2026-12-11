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

# Undo mounts and open LUKS containers left over from an earlier attempt.
release_target() {
    if (( DRY_RUN )); then
        run umount -R /mnt
        run cryptsetup close "$CRYPT_NAME"
        return 0
    fi
    swapoff -a 2>/dev/null || true
    umount -R /mnt 2>/dev/null || true
    cryptsetup close "$CRYPT_NAME" 2>/dev/null || true
}

partition_disk() {
    banner "$C_CYAN" "Partitioning ${DISK}"
    release_target
    run wipefs -af "$DISK"
    run sgdisk -Z "$DISK"
    run sgdisk -a 2048 -o "$DISK"

    if is_uefi; then
        run sgdisk -n 1::+1GiB --typecode=1:ef00 --change-name=1:EFIBOOT "$DISK"
        run sgdisk -n 2::-0    --typecode=2:8300 --change-name=2:ROOT    "$DISK"
        BOOT_PART=$(partition_path "$DISK" 1)
        ROOT_PART=$(partition_path "$DISK" 2)
    else
        run sgdisk -n 1::+1M   --typecode=1:ef02 --change-name=1:BIOSBOOT "$DISK"
        run sgdisk -n 2::+1GiB --typecode=2:ef00 --change-name=2:EFIBOOT  "$DISK"
        run sgdisk -n 3::-0    --typecode=3:8300 --change-name=3:ROOT     "$DISK"
        run sgdisk -A 1:set:2 "$DISK"   # legacy BIOS bootable flag (some firmware needs one)
        BOOT_PART=$(partition_path "$DISK" 2)
        ROOT_PART=$(partition_path "$DISK" 3)
    fi
    run partprobe "$DISK"
    run udevadm settle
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
