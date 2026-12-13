#!/bin/bash
#
# Automated Arch Linux installer, modelled on the official 'archinstall':
# answer everything first, review it in one menu, then install.
#
# Usage: ./arch-install.sh [options]   (run with --help for the list)

set -Eeuo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/ui.sh
source "${SCRIPT_DIR}/lib/ui.sh"
# shellcheck source=lib/config.sh
source "${SCRIPT_DIR}/lib/config.sh"
# shellcheck source=lib/menu.sh
source "${SCRIPT_DIR}/lib/menu.sh"
# shellcheck source=lib/disk.sh
source "${SCRIPT_DIR}/lib/disk.sh"
# shellcheck source=lib/system.sh
source "${SCRIPT_DIR}/lib/system.sh"
# shellcheck source=lib/bootloader.sh
source "${SCRIPT_DIR}/lib/bootloader.sh"

usage() {
    cat <<EOF
Usage: $(basename "$0") [options]

Installs Arch Linux. Without options it asks every question, then shows a
summary you can change before anything is written to disk.

Options:
  --config FILE   Load settings from FILE (KEY=value lines, see examples/install.conf).
  --creds FILE    Load passwords from FILE (see examples/creds.conf).
  --silent        Do not ask anything: install straight from --config and --creds.
                  The disk is wiped without asking for confirmation.
  --dry-run       Show every command that would run, without changing anything.
  -h, --help      Show this help.

Examples:
  $(basename "$0")
  $(basename "$0") --config install.conf
  $(basename "$0") --config install.conf --creds creds.conf --silent
EOF
}

CONFIG_FILE=""
CREDS_FILE=""
while (( $# )); do
    case $1 in
        --config)  CONFIG_FILE=${2:?--config needs a file}; shift 2;;
        --creds)   CREDS_FILE=${2:?--creds needs a file}; shift 2;;
        --silent)  SILENT=1; shift;;
        --dry-run) DRY_RUN=1; shift;;
        -h|--help) usage; exit 0;;
        *) usage >&2; die "Unknown option: $1";;
    esac
done

# Log everything to a file and to the screen
LOG_FILE=${LOG_FILE:-/tmp/archsetup.log}
exec > >(tee -a "$LOG_FILE") 2>&1

on_error() {
    local status=$1 cmd=$2
    # When the failing command ran through run(), show the real command
    if [[ "$cmd" == '"$@"' || "$cmd" == *'| "$@"' ]] && [[ -n "$LAST_RUN_CMD" ]]; then
        cmd=$LAST_RUN_CMD
    fi
    # Report the first caller that is not one of the run() helpers
    local i where=""
    for (( i = 1; i < ${#FUNCNAME[@]}; i++ )); do
        case ${FUNCNAME[$i]} in run|run_with_input|in_chroot) continue;; esac
        where="${BASH_SOURCE[$i]#"${SCRIPT_DIR}/"} line ${BASH_LINENO[$((i - 1))]}, in ${FUNCNAME[$i]}"
        break
    done
    printf '\n%sERROR:%s this command failed (exit code %s):\n    %s\n' \
        "${C_RED}${C_BOLD}" "${C_RESET}" "$status" "$cmd" >&2
    [[ -n "$where" ]] && printf '  at %s\n' "$where" >&2
    printf 'The full log is in %s.\n' "$LOG_FILE" >&2
    printf 'Anything already mounted is still under /mnt, so you can look around.\n' >&2
}
trap 'on_error "$?" "$BASH_COMMAND"' ERR

REBOOT_DELAY=${REBOOT_DELAY:-20}

# Unmount the new system cleanly and restart into it.
reboot_now() {
    info "Unmounting the new system and restarting..."
    run sync
    if (( DRY_RUN )); then
        run umount -R /mnt
    else
        umount -R /mnt || true
    fi
    if [[ "$ENCRYPT" == "yes" ]]; then
        run cryptsetup close "$CRYPT_NAME" || true
    fi
    run reboot
}

# Count down on one line. Returns 0 when it reaches zero, 1 if a key was pressed.
countdown() {
    local seconds=$1 key
    if [[ -t 0 ]]; then
        # Ignore keys that were pressed while the install was running
        while read -rsn1 -t 0.01 key; do :; done
    fi
    while (( seconds > 0 )); do
        local unit=seconds
        (( seconds == 1 )) && unit=second
        printf '\r\033[2K%sRestarting in %2d %s...%s (press any key to cancel)' \
            "${C_GREEN}${C_BOLD}" "$seconds" "$unit" "${C_RESET}"
        if [[ -t 0 ]]; then
            if read -rsn1 -t 1 key; then
                printf '\n'
                return 1
            fi
        else
            sleep 1
        fi
        seconds=$((seconds - 1))
    done
    printf '\r\033[2K%sRestarting now.%s\n' "${C_GREEN}${C_BOLD}" "${C_RESET}"
}

finish_menu() {
    banner "$C_MAGENTA" "Arch Linux has been installed!"
    echo "The log and the settings used are saved in /var/log/archsetup/ on the new system."
    echo "Remove the installation USB stick when the screen goes dark, so the computer"
    echo "starts your new system instead of the installer."
    echo

    if countdown "$REBOOT_DELAY"; then
        reboot_now
        return 0
    fi

    echo "Restart cancelled."
    if (( SILENT )); then
        echo "Run 'umount -R /mnt' and 'reboot' when you are ready."
        return 0
    fi
    echo "What next?"
    select_option "Restart into the new system now" "Open a shell in the new system (arch-chroot)" "Exit to the live environment"
    case $SELECTED in
        0)
            reboot_now
            ;;
        1)
            echo "Type 'exit' to leave. Then run 'umount -R /mnt' and 'reboot'."
            run arch-chroot /mnt || true
            ;;
        2)
            echo "Run 'umount -R /mnt' and 'reboot' when you are ready."
            ;;
    esac
}

main() {
    preflight_checks
    detect_boot_mode
    set_defaults

    if [[ -n "$CONFIG_FILE" ]]; then
        load_config "$CONFIG_FILE" "${CONFIG_KEYS[@]}"
    fi
    if [[ -n "$CREDS_FILE" ]]; then
        load_config "$CREDS_FILE" "${CRED_KEYS[@]}"
    fi

    if (( SILENT )); then
        local problems
        problems=$(config_problems)
        if [[ -n "$problems" ]]; then
            printf '  - %s\n' "${problems//$'\n'/$'\n'  - }" >&2
            die "The settings above are missing or invalid, so the silent install cannot start."
        fi
    else
        [[ -n "$TIMEZONE" ]] || TIMEZONE=$(detect_timezone)
        main_menu
    fi
    confirm_install

    # Nothing has been written to disk before this point.
    prepare_live_environment
    check_extra_packages
    partition_disk
    format_and_mount
    install_base
    configure_pacman
    configure_system
    install_packages
    setup_users
    configure_initramfs
    install_bootloader
    enable_services
    save_install_record
    finish_menu
}

main
