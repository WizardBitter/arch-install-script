#!/bin/bash

# Stop on the first error, on unset variables and on failures inside pipes.
set -Eeuo pipefail

# Redirect stdout and stderr to archsetup.txt and still output to console
LOG_FILE="${PWD}/archsetup.txt"
exec > >(tee -i "${LOG_FILE}")
exec 2>&1

# Report where the script failed instead of carrying on silently
trap 'echo -e "\n\033[31m\033[1mERROR! Command failed on line ${LINENO}: ${BASH_COMMAND}\033[0m\nSee ${LOG_FILE} for details." >&2' ERR

# Color definitions
C_BOLD="\033[1m"
C_BLUE="\033[34m"
C_GREEN="\033[32m"
C_RED="\033[31m"
C_YELLOW="\033[33m"
C_MAGENTA="\033[35m"
C_CYAN="\033[36m"
C_RESET="\033[0m"

# Display the logo with color and style
logo() {
    # Arch Linux ASCII art
    echo -e "${C_BLUE}${C_BOLD}"
    echo -e "                                       -\`"
    echo -e "                                       .o+\`"
    echo -e "                                      \`ooo/"
    echo -e "                                     \`+oooo:"
    echo -e "                                    \`+oooooo:"
    echo -e "                                    -+oooooo+:"
    echo -e "                                  \`/:-:++oooo+:"
    echo -e "                                 \`/++++/+++++++:"
    echo -e "                                \`/++++++++++++++:"
    echo -e "                               \`/+++ooooooooooooo/\`"
    echo -e "                              ./ooosssso++osssssso+\`"
    echo -e "                             .oossssso-\`\`\`\`/ossssss+\`"
    echo -e "                            -osssssso.      :ssssssso."
    echo -e "                           :osssssss/        osssso+++."
    echo -e "                          /ossssssss/        +ssssooo/-"
    echo -e "                        \`/ossssso+/:-        -:/+osssso+-"
    echo -e "                       \`+sso+:-\`                 \`.-/+oso:"
    echo -e "                      \`++:.                           \`-/+/"
    echo -e "                     \`\`                                 \`/"
    echo -e "-------------------------------------------------------------------------------------------"
    echo -e "                   Introducing the Automated Arch Linux Installer, baby!                   "
    echo -e "It's your one-stop ticket to a sleek, streamlined Arch experience without all the hassle!  "
    echo -e "-------------------------------------------------------------------------------------------"
    echo -e "${C_RESET}"
}

die() {
    echo -e "${C_RED}${C_BOLD}ERROR! $*${C_RESET}" >&2
    exit 1
}

#Verifying Arch Linux ISO is Booted
if [ ! -f /usr/bin/pacstrap ]; then
    die "This script must be run from an Arch Linux ISO environment."
fi

root_check() {
    if [[ "$(id -u)" != "0" ]]; then
        die "This script must be run under the 'root' user!"
    fi
}

docker_check() {
    if awk -F/ '$2 == "docker"' /proc/self/cgroup | read -r; then
        die "Docker container is not supported (at the moment)"
    elif [[ -f /.dockerenv ]]; then
        die "Docker container is not supported (at the moment)"
    fi
}

arch_check() {
    if [[ ! -e /etc/arch-release ]]; then
        die "This script must be run in Arch Linux!"
    fi
}

pacman_check() {
    if [[ -f /var/lib/pacman/db.lck ]]; then
        die "Pacman is blocked. If not running remove /var/lib/pacman/db.lck."
    fi
}

background_checks() {
    root_check
    arch_check
    pacman_check
    docker_check
}

# Arrow-key menu. The chosen index is stored in SELECTED.
# (It is not returned as an exit status, because a non-zero status would
# stop the script under 'set -e'.)
select_option() {
    local options=("$@")
    local num_options=${#options[@]}
    local selected=0
    local last_selected=-1
    local key=""

    while true; do
        # Move cursor up to the start of the menu
        if [ $last_selected -ne -1 ]; then
            echo -ne "\033[${num_options}A"
        fi

        if [ $last_selected -eq -1 ]; then
            echo "Please select an option using the arrow keys and Enter:"
        fi
        for i in "${!options[@]}"; do
            if [ "$i" -eq $selected ]; then
                echo "> ${options[$i]}"
            else
                echo "  ${options[$i]}"
            fi
        done

        last_selected=$selected

        # Read user input
        read -rsn1 key || true
        case $key in
            $'\x1b') # ESC sequence
                read -rsn2 -t 0.1 key || true
                case $key in
                    '[A') # Up arrow
                        selected=$((selected - 1))
                        if [ $selected -lt 0 ]; then
                            selected=$((num_options - 1))
                        fi
                        ;;
                    '[B') # Down arrow
                        selected=$((selected + 1))
                        if [ $selected -ge $num_options ]; then
                            selected=0
                        fi
                        ;;
                esac
                ;;
            '') # Enter key
                break
                ;;
        esac
    done

    SELECTED=$selected
}

# Ask for a password twice and store it in the variable named by $1.
set_password() {
    local var_name=$1
    local label=${2:-password}
    local pass1 pass2
    while true; do
        read -rs -p "Please enter ${label}: " pass1
        echo
        read -rs -p "Please re-enter ${label}: " pass2
        echo
        if [[ -z "$pass1" ]]; then
            echo "ERROR! The ${label} cannot be empty."
        elif [[ "$pass1" != "$pass2" ]]; then
            echo "ERROR! Passwords do not match."
        else
            break
        fi
    done
    printf -v "$var_name" '%s' "$pass1"
    export "${var_name?}"
}

# New function to select desktop environment
desktop_environment() {
    echo -ne "
    Please select your desired desktop environment:
    "
    options=("GNOME" "KDE Plasma" "XFCE" "Cosmic" "No Desktop Environment" "exit")
    select_option "${options[@]}"

    case $SELECTED in
    0) export DE=gnome;;
    1) export DE=kde;;
    2) export DE=xfce;;
    3) export DE=cosmic;;
    4) export DE=none;;
    5) exit 0;;
    esac
}

filesystem () {
    echo -ne "
    Please select the file system for the root partition
    (the boot/EFI partition is always FAT32)
    "
    options=("ext4" "btrfs" "luks (encrypted btrfs)" "exit")
    select_option "${options[@]}"

    case $SELECTED in
    0) export FS=ext4;;
    1) export FS=btrfs;;
    2)
        set_password "LUKS_PASSWORD" "disk encryption password"
        export FS=luks
        ;;
    3) exit 0;;
    esac

    # btrfs mount options. btrfs detects SSDs on its own, so no 'ssd' flag is
    # needed, and the default commit interval is kept to limit data loss on a crash.
    export MOUNT_OPTIONS="noatime,compress=zstd"
}

timezone () {
    local time_zone
    time_zone="$(curl -fsS --max-time 5 https://ipapi.co/timezone 2>/dev/null || true)"

    if [[ -n "$time_zone" && -f "/usr/share/zoneinfo/${time_zone}" ]]; then
        echo -ne "
    System detected your timezone to be '$time_zone' \n"
        echo -ne "Is this correct?
    "
        options=("Yes" "No")
        select_option "${options[@]}"
        if [[ $SELECTED -eq 0 ]]; then
            echo "${time_zone} set as timezone"
            export TIMEZONE=$time_zone
            return
        fi
    else
        echo "Could not detect your timezone automatically."
    fi

    while true; do
        read -r -p "Please enter your desired timezone e.g. Europe/London : " time_zone
        if [[ -n "$time_zone" && -f "/usr/share/zoneinfo/${time_zone}" ]]; then
            break
        fi
        echo "'${time_zone}' is not a valid timezone. See /usr/share/zoneinfo for the list."
    done
    echo "${time_zone} set as timezone"
    export TIMEZONE=$time_zone
}

keymap () {
    echo -ne "
    Please select key board layout from this list"
    # shellcheck disable=SC1010 # "fi" here is the Finnish keymap
    options=(us by ca cf cz de dk es et fa fi fr gr hu il it lt lv mk nl no pl ro ru se sg ua uk)

    select_option "${options[@]}"
    keymap=${options[$SELECTED]}

    # The console keymap name is not always the same as the X11/Wayland one
    case $keymap in
        uk) xkb_layout=gb;;
        cf) xkb_layout=ca;;
        et) xkb_layout=ee;;
        fa) xkb_layout=ir;;
        sg) xkb_layout=ch;;
        *)  xkb_layout=$keymap;;
    esac

    echo -ne "Your key boards layout: ${keymap} \n"
    export KEYMAP=$keymap
    export XKB_LAYOUT=$xkb_layout
}

diskpart () {

echo -ne "
${C_RED}${C_BOLD}
-------------------------------------------------------------------------------------
    Whoa there, Hold your horses!
    This bad boy is about to wipe the disk clean and erase all your precious data!
    Make sure you know what you're getting into...
    'cause once it's gone...
    it's gone for good!

    BACKUP YOUR STUFF BEFORE YOU GO ANY FURTHER!

    I CAN'T BE HELD LIABLE FOR ANY DATA DRAMA!
-------------------------------------------------------------------------------------
${C_RESET}
"

    # Don't offer the USB stick / CD the live ISO was booted from
    local boot_disk="" boot_src
    boot_src=$(findmnt -no SOURCE /run/archiso/bootmnt 2>/dev/null || true)
    if [[ -n "$boot_src" ]]; then
        boot_disk="/dev/$(lsblk -no PKNAME "$boot_src" 2>/dev/null | awk 'NR==1')"
    fi

    options=()
    while read -r name size; do
        [[ "$name" == "$boot_disk" ]] && continue
        options+=("${name}|${size}")
    done < <(lsblk -dpno NAME,SIZE,TYPE | awk '$3=="disk"{print $1, $2}')

    if [[ ${#options[@]} -eq 0 ]]; then
        die "No disk found to install on."
    fi

    echo "Select the disk to install on:"
    select_option "${options[@]}"
    disk=${options[$SELECTED]%|*}

    echo -e "\n${disk} selected \n"
    lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS "$disk"
    echo
    local confirm
    read -r -p "ALL data on ${disk} will be erased. Type YES (in capitals) to continue: " confirm
    if [[ "$confirm" != "YES" ]]; then
        echo "Aborted. Nothing was changed."
        exit 1
    fi
    export DISK=$disk
}

userinfo () {
    while true
    do
            read -r -p "Please enter username: " username
            # useradd only accepts lowercase names, so check the name as typed
            if [[ "${username}" =~ ^[a-z_]([a-z0-9_-]{0,31}|[a-z0-9_-]{0,30}\$)$ ]]
            then
                    break
            fi
            echo "Incorrect username. Use lowercase letters, digits, '-' and '_'."
    done
    export USERNAME=$username

    set_password "PASSWORD" "password for ${username}"

    while true
    do
            read -r -p "Please name your machine: " name_of_machine
            if [[ "${name_of_machine,,}" =~ ^[a-z][a-z0-9_.-]{0,62}[a-z0-9]$ ]]
            then
                    break
            fi
            read -r -p "Hostname doesn't seem correct. Do you still want to save it? (y/n)" force
            if [[ "${force,,}" = "y" ]]
            then
                    break
            fi
    done
    export NAME_OF_MACHINE=$name_of_machine
}

# Detect GPUs and pick driver packages. Every GPU found is handled, so
# laptops with Intel/AMD + NVIDIA get drivers for both.
gpu_drivers () {
    local gpu_type
    gpu_type=$(lspci | grep -E "VGA|3D|Display" || true)
    GPU_PACKAGES=()

    if grep -q "Intel" <<< "$gpu_type"; then
        echo "Intel graphics detected"
        GPU_PACKAGES+=(mesa lib32-mesa vulkan-intel lib32-vulkan-intel intel-media-driver libva-intel-driver libva-utils)
    fi
    if grep -Eq "AMD|ATI|Radeon" <<< "$gpu_type"; then
        echo "AMD graphics detected"
        GPU_PACKAGES+=(mesa lib32-mesa vulkan-radeon lib32-vulkan-radeon libva-utils)
    fi
    if grep -Eq "NVIDIA|GeForce" <<< "$gpu_type"; then
        echo -ne "
    NVIDIA graphics detected. Please select your NVIDIA driver:
    "
        options=("nvidia-open-dkms (Open modules - GTX 16xx / RTX 20xx and newer)"
                 "nvidia-dkms (Proprietary - older cards, if still in the repos)"
                 "Skip (install a driver yourself later)")
        select_option "${options[@]}"
        case $SELECTED in
            0) GPU_PACKAGES+=(nvidia-open-dkms nvidia-utils lib32-nvidia-utils);;
            1) GPU_PACKAGES+=(nvidia-dkms nvidia-utils lib32-nvidia-utils);;
            2) echo "Skipping NVIDIA driver installation...";;
        esac
    fi
    export GPU_PACKAGES_STR="${GPU_PACKAGES[*]}"
}

# Starting functions
background_checks
clear
logo
userinfo
clear
logo
desktop_environment
clear
logo
diskpart
clear
logo
filesystem
clear
logo
timezone
clear
logo
keymap
clear
logo
gpu_drivers

echo "Setting up mirrors for optimal download"
iso=$(curl -4 -fsS --max-time 5 ifconfig.co/country-iso 2>/dev/null || true)
timedatectl set-ntp true
pacman -Sy --noconfirm archlinux-keyring
pacman -S --noconfirm --needed pacman-contrib terminus-font reflector rsync
setfont ter-v18b || true
sed -i 's/^#ParallelDownloads/ParallelDownloads/' /etc/pacman.conf
cp /etc/pacman.d/mirrorlist /etc/pacman.d/mirrorlist.backup
echo -ne "
${C_YELLOW}${C_BOLD}
-------------------------------------------------------------------------
                    Setting up ${iso:-fastest} mirrors for faster downloads
-------------------------------------------------------------------------
${C_RESET}
"
reflector_args=(-a 48 -f 5 -l 20 --sort rate --save /etc/pacman.d/mirrorlist)
if [[ -n "$iso" ]]; then
    reflector_args+=(-c "$iso")
fi
if ! reflector "${reflector_args[@]}"; then
    echo "reflector failed, keeping the original mirror list"
    cp /etc/pacman.d/mirrorlist.backup /etc/pacman.d/mirrorlist
fi
mkdir -p /mnt

echo -ne "
${C_GREEN}${C_BOLD}
-------------------------------------------------------------------------
                    Installing Prerequisites
-------------------------------------------------------------------------
${C_RESET}
"
# Only tools the installer itself needs (no glibc: upgrading it on the live ISO
# is a partial upgrade that can break the live environment)
pacman -S --noconfirm --needed gptfdisk btrfs-progs
echo -ne "
${C_CYAN}${C_BOLD}
-------------------------------------------------------------------------
                    Formatting Disk
-------------------------------------------------------------------------
${C_RESET}
"
# make sure nothing from an earlier attempt is still mounted or open
umount -A --recursive /mnt 2>/dev/null || true
cryptsetup close ROOT 2>/dev/null || true
sgdisk -Z "${DISK}" # zap all on disk
sgdisk -a 2048 -o "${DISK}" # new gpt disk 2048 alignment

# create partitions
sgdisk -n 1::+1M --typecode=1:ef02 --change-name=1:'BIOSBOOT' "${DISK}"
sgdisk -n 2::+1GiB --typecode=2:ef00 --change-name=2:'EFIBOOT' "${DISK}"
sgdisk -n 3::-0 --typecode=3:8300 --change-name=3:'ROOT' "${DISK}"
if [[ ! -d "/sys/firmware/efi" ]]; then
    sgdisk -A 1:set:2 "${DISK}"
fi
partprobe "${DISK}"
udevadm settle

echo -ne "
${C_BLUE}${C_BOLD}
-------------------------------------------------------------------------
                    Creating Filesystems
-------------------------------------------------------------------------
${C_RESET}
"
# ROOT_DEVICE is the block device that holds the root filesystem: the
# partition itself, or the opened LUKS container for encrypted installs.
createsubvolumes () {
    btrfs subvolume create /mnt/@
    btrfs subvolume create /mnt/@home
}

mountallsubvol () {
    mount -o "${MOUNT_OPTIONS}",subvol=@home "${ROOT_DEVICE}" /mnt/home
}

subvolumesetup () {
    createsubvolumes
    umount /mnt
    mount -o "${MOUNT_OPTIONS}",subvol=@ "${ROOT_DEVICE}" /mnt
    mkdir -p /mnt/home
    mountallsubvol
}

# The kernel adds a 'p' before the partition number when the disk name ends
# in a digit (nvme0n1p2, mmcblk0p2, loop0p2) but not otherwise (sda2, vda2).
if [[ "${DISK}" =~ [0-9]$ ]]; then
    partition2=${DISK}p2
    partition3=${DISK}p3
else
    partition2=${DISK}2
    partition3=${DISK}3
fi

ENCRYPTED_PARTITION_UUID=""
mkfs.vfat -F32 -n "EFIBOOT" "${partition2}"
if [[ "${FS}" == "btrfs" ]]; then
    ROOT_DEVICE=${partition3}
    mkfs.btrfs -f -L ROOT "${ROOT_DEVICE}"
    mount -t btrfs "${ROOT_DEVICE}" /mnt
    subvolumesetup
elif [[ "${FS}" == "ext4" ]]; then
    ROOT_DEVICE=${partition3}
    mkfs.ext4 -F -L ROOT "${ROOT_DEVICE}"
    mount -t ext4 "${ROOT_DEVICE}" /mnt
elif [[ "${FS}" == "luks" ]]; then
    printf '%s' "${LUKS_PASSWORD}" | cryptsetup -q --type luks2 luksFormat "${partition3}" -
    printf '%s' "${LUKS_PASSWORD}" | cryptsetup open "${partition3}" ROOT -
    ROOT_DEVICE=/dev/mapper/ROOT
    # format the opened container, not the raw partition (that would wipe the LUKS header)
    mkfs.btrfs -f -L ROOT "${ROOT_DEVICE}"
    mount -t btrfs "${ROOT_DEVICE}" /mnt
    subvolumesetup
    ENCRYPTED_PARTITION_UUID=$(blkid -s UUID -o value "${partition3}")
fi

sync
if ! mountpoint -q /mnt; then
    die "Failed to mount ${ROOT_DEVICE} to /mnt. Can not continue."
fi
mkdir -p /mnt/boot
mount -t vfat "${partition2}" /mnt/boot
if ! mountpoint -q /mnt/boot; then
    die "Failed to mount the boot partition ${partition2} to /mnt/boot. Can not continue."
fi

echo -ne "
${C_CYAN}${C_BOLD}
-------------------------------------------------------------------------
                    Arch Install on Main Drive
-------------------------------------------------------------------------
${C_RESET}
"
# Ensure the pacman keyring is initialized
pacman-key --init
pacman-key --populate archlinux

# Build the base package list
base_packages=(base base-devel linux linux-headers linux-firmware sudo vim nano grub git networkmanager)
if [[ -d "/sys/firmware/efi" ]]; then
    base_packages+=(efibootmgr)
fi
if [[ "${FS}" == "btrfs" || "${FS}" == "luks" ]]; then
    base_packages+=(btrfs-progs)
fi
if [[ "${FS}" == "luks" ]]; then
    base_packages+=(cryptsetup)
fi
if grep -q "GenuineIntel" /proc/cpuinfo; then
    echo "Adding Intel microcode"
    base_packages+=(intel-ucode)
elif grep -q "AuthenticAMD" /proc/cpuinfo; then
    echo "Adding AMD microcode"
    base_packages+=(amd-ucode)
fi

# Install essential packages
echo "Installing base system..."
if ! pacstrap -K /mnt "${base_packages[@]}" --noconfirm --needed; then
    echo "Error: Failed to install base system packages"
    echo "Trying alternative mirror..."
    # Update mirrorlist and try again
    reflector --latest 5 --sort rate --save /etc/pacman.d/mirrorlist || true
    if ! pacstrap -K /mnt "${base_packages[@]}" --noconfirm --needed; then
        die "Installation failed. Please check your internet connection and try again."
    fi
fi

# Copy mirrorlist
cp /etc/pacman.d/mirrorlist /mnt/etc/pacman.d/mirrorlist

# Generate fstab
echo "Generating fstab..."
if ! genfstab -U /mnt >> /mnt/etc/fstab; then
    die "Failed to generate fstab"
fi

echo "
Generated /etc/fstab:
"
cat /mnt/etc/fstab

echo -ne "
${C_GREEN}${C_BOLD}
-------------------------------------------------------------------------
                    Checking for low memory systems <8G
-------------------------------------------------------------------------
${C_RESET}
"
TOTAL_MEM=$(grep -i 'memtotal' /proc/meminfo | grep -o '[[:digit:]]*')
if [[  $TOTAL_MEM -lt 8000000 ]]; then
    mkdir -p /mnt/opt/swap
    if findmnt -n -o FSTYPE /mnt | grep -q btrfs; then
        # btrfs needs a NOCOW, uncompressed file for swap
        btrfs filesystem mkswapfile --size 2g /mnt/opt/swap/swapfile
    else
        dd if=/dev/zero of=/mnt/opt/swap/swapfile bs=1M count=2048 status=progress
        chmod 600 /mnt/opt/swap/swapfile
        mkswap /mnt/opt/swap/swapfile
    fi
    echo "/opt/swap/swapfile    none    swap    defaults    0    0" >> /mnt/etc/fstab
fi

# Everything in this script runs inside the new system. It is written to a
# file and run from there (instead of being fed to bash on stdin) and the heredoc
# delimiter is quoted ('EOF'), so the outer shell does not expand anything
# inside it. The values it needs are passed in as environment variables below.
cat > /mnt/root/archsetup-chroot.sh <<'EOF'
set -Eeuo pipefail
trap 'echo -e "\n\033[31m\033[1mERROR! (inside chroot) Command failed on line ${LINENO}: ${BASH_COMMAND}\033[0m" >&2' ERR

C_BOLD="\033[1m"; C_BLUE="\033[34m"; C_GREEN="\033[32m"; C_YELLOW="\033[33m"
C_MAGENTA="\033[35m"; C_CYAN="\033[36m"; C_RESET="\033[0m"

banner() {
    echo -ne "
${1}${C_BOLD}
-------------------------------------------------------------------------
                    ${2}
-------------------------------------------------------------------------
${C_RESET}
"
}

banner "${C_YELLOW}" "Configuring pacman"
#Add parallel downloading
sed -i 's/^#ParallelDownloads/ParallelDownloads/' /etc/pacman.conf
#Set colors and enable the easter egg
sed -i 's/^#Color/Color\nILoveCandy/' /etc/pacman.conf
#Enable multilib (needed for the lib32 graphics packages)
sed -i "/\[multilib\]/,/Include/"'s/^#//' /etc/pacman.conf
pacman -Sy --noconfirm
pacman -S --noconfirm --needed pacman-contrib curl reflector rsync wget

nc=$(nproc)
banner "${C_BLUE}" "You have ${nc} cores. Setting makepkg to use them."
TOTAL_MEM=$(grep -i 'memtotal' /proc/meminfo | grep -o '[[:digit:]]*')
if [[ $TOTAL_MEM -gt 8000000 ]]; then
    sed -i "s/^#MAKEFLAGS=\"-j[0-9]*\"/MAKEFLAGS=\"-j${nc}\"/" /etc/makepkg.conf
fi

banner "${C_GREEN}" "Setup Language to US and set locale"
sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
locale-gen
# timedatectl/localectl need a running systemd, which a chroot doesn't have,
# so write the files directly.
echo "LANG=en_US.UTF-8" > /etc/locale.conf
ln -sf "/usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
hwclock --systohc || echo "Warning: could not set the hardware clock"

# Set keymaps
echo "KEYMAP=${KEYMAP}" > /etc/vconsole.conf
echo "XKBLAYOUT=${XKB_LAYOUT}" >> /etc/vconsole.conf

echo "${NAME_OF_MACHINE}" > /etc/hostname

banner "${C_MAGENTA}" "Installing DE and Packages"
# Install Desktop Environment based on selection
case ${DE} in
    gnome)
        echo "Installing GNOME..."
        pacman -S --noconfirm --needed gnome gnome-tweaks power-profiles-daemon bluez bluez-utils ntfs-3g file-roller
        ;;
    kde)
        echo "Installing KDE Plasma..."
        pacman -S --noconfirm --needed plasma-meta sddm konsole kate dolphin ark plasma-workspace power-profiles-daemon bluez bluez-utils ntfs-3g
        ;;
    xfce)
        echo "Installing XFCE..."
        pacman -S --noconfirm --needed xorg xfce4 xfce4-goodies lightdm lightdm-gtk-greeter network-manager-applet power-profiles-daemon bluez bluez-utils blueman pavucontrol gvfs ark firefox firefox-ublock-origin ntfs-3g
        ;;
    cosmic)
        echo "Installing Cosmic..."
        pacman -S --noconfirm --needed cosmic power-profiles-daemon bluez bluez-utils ntfs-3g file-roller
        ;;
    none)
        echo "Skipping desktop environment installation..."
        pacman -S --noconfirm --needed ntfs-3g
        ;;
esac

banner "${C_CYAN}" "Installing Graphics Drivers"
read -r -a GPU_PACKAGES <<< "${GPU_PACKAGES_STR}"
if [[ ${#GPU_PACKAGES[@]} -gt 0 ]]; then
    # nvidia-dkms may have been dropped from the repos; fall back to the open modules
    if [[ " ${GPU_PACKAGES[*]} " == *" nvidia-dkms "* ]] && ! pacman -Si nvidia-dkms &>/dev/null; then
        echo "nvidia-dkms is not in the repositories any more, installing nvidia-open-dkms instead."
        echo "If your card is too old for it, install a legacy driver from the AUR after rebooting."
        GPU_PACKAGES=("${GPU_PACKAGES[@]/#nvidia-dkms/nvidia-open-dkms}")
    fi
    pacman -S --noconfirm --needed "${GPU_PACKAGES[@]}"
else
    echo "No graphics driver packages to install."
fi

banner "${C_BLUE}" "Adding User"
useradd -m -G wheel -s /bin/bash "${USERNAME}"
echo "${USERNAME} created, home directory created, added to wheel group, default shell set to /bin/bash"
# Give the wheel group sudo rights through a drop-in file and check it is valid
echo '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/10-wheel
chmod 440 /etc/sudoers.d/10-wheel
visudo -cf /etc/sudoers.d/10-wheel

if [[ ${FS} == "luks" ]]; then
    banner "${C_YELLOW}" "Configuring initramfs for encryption"
    # Only edit the active HOOKS= line, never the comments.
    if grep -Eq '^HOOKS=.*\bsystemd\b' /etc/mkinitcpio.conf; then
        # systemd-based initramfs (the default since 2024)
        sed -i '/^HOOKS=/ s/\bfilesystems\b/sd-encrypt filesystems/' /etc/mkinitcpio.conf
        CRYPT_CMDLINE="rd.luks.name=${ENCRYPTED_PARTITION_UUID}=ROOT root=/dev/mapper/ROOT"
    else
        # older busybox-based initramfs
        sed -i '/^HOOKS=/ s/\bfilesystems\b/encrypt filesystems/' /etc/mkinitcpio.conf
        CRYPT_CMDLINE="cryptdevice=UUID=${ENCRYPTED_PARTITION_UUID}:ROOT root=/dev/mapper/ROOT"
    fi
    grep '^HOOKS=' /etc/mkinitcpio.conf
fi
mkinitcpio -P

banner "${C_YELLOW}" "Creating (and Theming) Grub Boot Menu"
if [[ -d "/sys/firmware/efi" ]]; then
    grub-install --target=x86_64-efi --efi-directory=/boot --bootloader-id=GRUB
else
    grub-install --target=i386-pc "${DISK}"
fi

if [[ "${FS}" == "luks" ]]; then
    sed -i "s%GRUB_CMDLINE_LINUX_DEFAULT=\"%GRUB_CMDLINE_LINUX_DEFAULT=\"${CRYPT_CMDLINE} %" /etc/default/grub
fi
sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT="[^"]*/& splash/' /etc/default/grub

echo -e "Installing Vimix Grub theme..."
THEME_DIR="/boot/grub/themes/Vimix"
[[ -f /etc/default/grub.bak ]] || cp -a /etc/default/grub /etc/default/grub.bak
# The theme is optional: if the download fails, keep the default GRUB look.
if git clone --depth 1 https://github.com/ChrisTitusTech/Top-5-Bootloader-Themes.git /tmp/grub-themes \
        && [[ -f /tmp/grub-themes/themes/Vimix/theme.txt ]]; then
    mkdir -p "${THEME_DIR}"
    cp -r /tmp/grub-themes/themes/Vimix/. "${THEME_DIR}/"
    sed -i '/GRUB_THEME=/d' /etc/default/grub
    echo "GRUB_THEME=\"${THEME_DIR}/theme.txt\"" >> /etc/default/grub
else
    echo "Could not download the GRUB theme, keeping the default look."
fi
rm -rf /tmp/grub-themes
grub-mkconfig -o /boot/grub/grub.cfg

banner "${C_BLUE}" "Enabling Essential Services"
# 'enable' only: '--now', 'start' and 'stop' don't work in a chroot
systemctl enable NetworkManager.service
systemctl enable systemd-timesyncd.service

# Enable display manager based on DE
case ${DE} in
    gnome)  systemctl enable gdm.service;;
    kde)    systemctl enable sddm.service;;
    xfce)   systemctl enable lightdm.service;;
    cosmic) systemctl enable cosmic-greeter.service;;
    none)   echo "No display manager to enable...";;
esac
if [[ ${DE} != "none" ]]; then
    systemctl enable bluetooth.service
    systemctl enable power-profiles-daemon.service
fi
EOF

arch-chroot /mnt /usr/bin/env \
    DISK="${DISK}" FS="${FS}" DE="${DE}" \
    TIMEZONE="${TIMEZONE}" KEYMAP="${KEYMAP}" XKB_LAYOUT="${XKB_LAYOUT}" \
    USERNAME="${USERNAME}" NAME_OF_MACHINE="${NAME_OF_MACHINE}" \
    ENCRYPTED_PARTITION_UUID="${ENCRYPTED_PARTITION_UUID}" \
    GPU_PACKAGES_STR="${GPU_PACKAGES_STR}" \
    /bin/bash /root/archsetup-chroot.sh
rm -f /mnt/root/archsetup-chroot.sh

# Set the user's password. It goes through stdin, so characters like $ ` " \
# in the password are never interpreted by a shell.
printf '%s:%s\n' "${USERNAME}" "${PASSWORD}" | arch-chroot /mnt chpasswd
echo "${USERNAME} password set"

# Keep the install log on the new system
mkdir -p /mnt/var/log
cp "${LOG_FILE}" /mnt/var/log/archsetup.txt || true

echo -ne "
${C_MAGENTA}${C_BOLD}
-------------------------------------------------------------------------
                    Installation Complete!
    The install log was saved to /var/log/archsetup.txt
    Run 'umount -R /mnt' and 'reboot' to start your new system.
-------------------------------------------------------------------------
${C_RESET}
"
