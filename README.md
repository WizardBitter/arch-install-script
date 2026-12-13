# Arch Linux Automated Installation Script

This script, inspired by Chris Titus Tech's [linutil](https://github.com/ChrisTitusTech/linutil), automates the installation of Arch Linux with customizable desktop environment options.

## Features

Modelled on the official [`archinstall`](https://github.com/archlinux/archinstall):

- **Ask first, install later**: answer the questions, then review every setting in one
  summary menu and change anything before a single byte is written to disk.
- **Desktop profiles**: GNOME, KDE Plasma, XFCE, COSMIC (alpha) or a minimal system.
  Each profile is one small file in `profiles/`, so adding a desktop means adding a file.
- **Disk setup**: btrfs (with `@`, `@home`, `@log`, `@pkg` and `@snapshots` subvolumes and
  zstd compression) or ext4, with optional LUKS2 full-disk encryption.
- **Bootloader**: systemd-boot (UEFI default) or GRUB (UEFI or BIOS), with an optional GRUB theme.
- **Kernel choice**: `linux`, `linux-lts`, `linux-zen` or `linux-hardened`.
- **Hardware**: CPU microcode and Intel / AMD / NVIDIA graphics drivers are detected automatically.
- **Sensible defaults**: PipeWire audio, zram swap, NetworkManager, `systemd-timesyncd`, `fstrim`.
- **Repeatable installs**: save your settings to a file and install again with `--config`,
  or fully unattended with `--silent`.
- **Safe to try**: `--dry-run` prints every command without changing anything.

## Installation Instructions

These instructions assume you are booted into an Arch Linux live environment (e.g., from an ISO).

### Step 1: Set Up Network (If Needed)

If you have a wired Ethernet connection, skip to Step 2.

1. Start the `iwctl` utility:
   ```bash
   iwctl
   ```
2. Scan for Wi-Fi networks:
   ```bash
   station wlan0 scan
   ```
3. Connect to your Wi-Fi network (replace `SSID` with your network name):
   ```bash
   station wlan0 connect 'SSID'
   ```
4. Verify the connection:
   ```bash
   station wlan0 show
   ```
   - Confirm an IP address is assigned. If not, recheck your SSID and password.
   - Exit `iwctl` with `Ctrl+D`.

### Step 2: Download and Run the Installation Script

1. Install `git` and clone the repository:
   ```bash
   pacman -Sy git --noconfirm
   git clone https://github.com/WizardBitter/arch-install-script.git
   cd arch-install-script
   ```

2. Run the script:
   ```bash
   ./arch-install.sh
   ```

3. Go through the summary menu with the arrow keys (or `j`/`k`) and Enter. At minimum,
   set the **Disk** and the **User**. When everything looks right, choose **Install**, then
   type `YES` to confirm that the disk may be erased.

4. When it finishes, the script tells you Arch Linux has been installed and restarts the
   computer after 20 seconds. Remove the USB stick when the screen goes dark. Press any key
   during the countdown to cancel; you can then restart, open a shell in the new system,
   or go back to the live environment.

#### Options

| Option | What it does |
| --- | --- |
| `--config FILE` | Load settings from a file. The menu still opens so you can review them. |
| `--creds FILE` | Load passwords from a separate file. |
| `--silent` | Install straight from `--config` and `--creds` without asking anything. The disk is wiped without confirmation. |
| `--dry-run` | Show every command that would run, without changing anything. |
| `--help` | Show the options. |

#### Repeatable and unattended installs

Choose **Save settings to a file** in the menu, or start from
[`examples/install.conf`](examples/install.conf). Passwords are never saved with the settings;
put them in a separate file like [`examples/creds.conf`](examples/creds.conf), keep it private
and delete it after installing.

```bash
./arch-install.sh --config install.conf                                # review in the menu
./arch-install.sh --config install.conf --creds creds.conf --silent    # no questions at all
```

Settings files are plain `KEY=value` lines. They are read as data, never run as a script, and
unknown keys are rejected. Every setting is checked before anything touches the disk.

After installing, the log and the settings used are saved in `/var/log/archsetup/` on the
new system.

#### Disk layout

| Boot mode | Partitions |
| --- | --- |
| UEFI | 1 GiB EFI system partition (`/boot`) + root |
| BIOS | 1 MiB BIOS boot partition + 1 GiB `/boot` + root (GRUB only) |

#### Project layout

```
arch-install.sh      entry point: options, menu, install steps in order
lib/common.sh        messages, logging, dry-run helpers, pre-flight checks
lib/ui.sh            arrow-key menu and prompts
lib/config.sh        defaults, settings files, validation
lib/menu.sh          one question per setting and the summary menu
lib/disk.sh          partitioning, encryption, filesystems, mounting
lib/system.sh        base install, locale/time/hostname, packages, users, services
lib/bootloader.sh    systemd-boot and GRUB
profiles/*.sh        one file per desktop: packages and services
```

### Step 3: After the First Start-Up (Recommended)

Your new system is a clean base. To add apps, tweaks and drivers, log in as the user you
created (not root) and use one of these tools:

#### Option 1: Chris Titus Tech's linutil, from the AUR

[linutil](https://github.com/ChrisTitusTech/linutil) is a menu-driven toolbox for setting up
Linux: apps, gaming, desktop tweaks, system updates and more. Installing it from the
[AUR](https://wiki.archlinux.org/title/Arch_User_Repository) makes it a normal package that
updates along with the rest of your system.

`base-devel` and `git` are already installed, so you can build it right away:

```bash
git clone https://aur.archlinux.org/linutil-bin.git
cd linutil-bin
makepkg -si
linutil
```

- `linutil-bin` is the pre-built release and installs fastest. Use `linutil` instead to build
  the same release from source.
- If you already use an AUR helper such as `paru` or `yay`, it's one command:
  `paru -S linutil-bin` (or `yay -S linutil-bin`).
- Run `makepkg` as your normal user, not as root; it will ask for your password when it
  needs `sudo`.

#### Option 2: Arch Linux Package Installer (by WizardBitter)

My own companion tool for installing a set of everyday packages on a fresh Arch system.
See its README for how to run it:
[github.com/WizardBitter/arch-package-installer](https://github.com/WizardBitter/arch-package-installer)

#### Other tools

- **XeroLinux Toolkit (XAPI)**:
   ```bash
   bash -c "$(curl -fsSL https://xerolinux.xyz/script/xapi.sh)"
   ```
- **linutil without installing it** (runs the latest version straight from the web):
   ```bash
   curl -fsSL https://christitus.com/linux | sh
   ```

These last two download and run a script from the internet; read it first if you are unsure.

### Step 4: Enjoy Your Arch Linux System!

## Important Considerations

- **Backup Data**: Always back up critical data before installation. While this script is designed to be safe, data loss is possible.
- **Review the Script**: Examine `arch-install.sh` and the `lib/` files before running to understand its actions.
- **Test in a VM first**: try `--dry-run`, then a real install in a virtual machine (UEFI and BIOS) before using real hardware.
- **COSMIC DE (Alpha)**: COSMIC is under active development and may be unstable. Use at your own risk.
- **Internet Connection**: A stable internet connection is required to download packages.

## References

- Chris Titus Tech’s `linutil`: [YouTube Tutorial](https://www.youtube.com/watch?v=PqGnlEmfYjM&t=639s)
- XeroLinux Toolkit: [YouTube Tutorial](https://www.youtube.com/watch?v=v0UPif52i5A)

## Contributing

Contributions are welcome! Fork the repository and submit a pull request with your changes.
