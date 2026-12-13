# shellcheck shell=bash
# Shared helpers: colours, messages, logging and the dry-run wrapper.

C_BOLD=$'\033[1m'
C_RED=$'\033[31m'
C_GREEN=$'\033[32m'
C_YELLOW=$'\033[33m'
C_BLUE=$'\033[34m'
C_MAGENTA=$'\033[35m'
C_CYAN=$'\033[36m'
C_RESET=$'\033[0m'

DRY_RUN=${DRY_RUN:-0}
LAST_RUN_CMD=""
SILENT=${SILENT:-0}

info() { printf '%s::%s %s\n' "${C_GREEN}${C_BOLD}" "${C_RESET}" "$*"; }
warn() { printf '%sWARNING:%s %s\n' "${C_YELLOW}${C_BOLD}" "${C_RESET}" "$*" >&2; }
die()  { printf '%sERROR:%s %s\n' "${C_RED}${C_BOLD}" "${C_RESET}" "$*" >&2; exit 1; }

banner() {
    local color=$1; shift
    printf '\n%s-------------------------------------------------------------------------\n' "${color}${C_BOLD}"
    printf '                    %s\n' "$*"
    printf -- '-------------------------------------------------------------------------%s\n\n' "${C_RESET}"
}

pause() {
    (( SILENT )) && return 0
    read -r -p "Press Enter to continue..." _ || true
}

# Print a command the way a shell would need it typed.
quote_cmd() {
    local out="" arg
    for arg in "$@"; do
        out+="$(printf '%q' "$arg") "
    done
    printf '%s' "${out% }"
}

# Run a command that changes the system. With --dry-run it is only printed.
run() {
    if (( DRY_RUN )); then
        printf '%s[dry-run]%s %s\n' "${C_CYAN}" "${C_RESET}" "$(quote_cmd "$@")"
    else
        LAST_RUN_CMD=$(quote_cmd "$@")
        "$@"
    fi
}

# Like run, but feeds a secret (a password) to the command on stdin.
# The secret is never printed, not even in dry-run mode.
run_with_input() {
    local input=$1; shift
    if (( DRY_RUN )); then
        printf '%s[dry-run]%s %s  (secret on stdin)\n' "${C_CYAN}" "${C_RESET}" "$(quote_cmd "$@")"
    else
        LAST_RUN_CMD=$(quote_cmd "$@")
        printf '%s' "$input" | "$@"
    fi
}

# Run a command inside the new system.
in_chroot() {
    run arch-chroot /mnt "$@"
}

# Write stdin to a file (replacing it), or show it with --dry-run.
write_file() {
    local path=$1 content
    content=$(cat)
    if (( DRY_RUN )); then
        printf '%s[dry-run]%s write %s:\n%s\n' "${C_CYAN}" "${C_RESET}" "$path" "$content" | sed '2,$s/^/    /'
    else
        mkdir -p "$(dirname "$path")"
        printf '%s\n' "$content" > "$path"
    fi
}

# Append stdin to a file, or show it with --dry-run.
append_file() {
    local path=$1 content
    content=$(cat)
    if (( DRY_RUN )); then
        printf '%s[dry-run]%s append to %s:\n%s\n' "${C_CYAN}" "${C_RESET}" "$path" "$content" | sed '2,$s/^/    /'
    else
        printf '%s\n' "$content" >> "$path"
    fi
}

# UUID of a block device (a placeholder in dry-run mode).
uuid_of() {
    if (( DRY_RUN )); then
        printf '<uuid-of-%s>' "$1"
    else
        blkid -s UUID -o value "$1"
    fi
}

is_uefi() { [[ "${BOOT_MODE}" == "uefi" ]]; }

detect_boot_mode() {
    # BOOT_MODE can be preset in the environment (useful with --dry-run).
    if [[ -z "${BOOT_MODE:-}" ]]; then
        if [[ -d /sys/firmware/efi ]]; then BOOT_MODE=uefi; else BOOT_MODE=bios; fi
    fi
}

logo() {
    printf '%s' "${C_BLUE}${C_BOLD}"
    cat <<'ART'
                                       -`
                                       .o+`
                                      `ooo/
                                     `+oooo:
                                    `+oooooo:
                                    -+oooooo+:
                                  `/:-:++oooo+:
                                 `/++++/+++++++:
                                `/++++++++++++++:
                               `/+++ooooooooooooo/`
                              ./ooosssso++osssssso+`
                             .oossssso-````/ossssss+`
                            -osssssso.      :ssssssso.
                           :osssssss/        osssso+++.
                          /ossssssss/        +ssssooo/-
                        `/ossssso+/:-        -:/+osssso+-
                       `+sso+:-`                 `.-/+oso:
                      `++:.                           `-/+/
                     ``                                 `/
-------------------------------------------------------------------------------------------
                   Introducing the Automated Arch Linux Installer, baby!
It's your one-stop ticket to a sleek, streamlined Arch experience without all the hassle!
-------------------------------------------------------------------------------------------
ART
    printf '%s\n' "${C_RESET}"
}

# Checks that the live environment can run an install.
preflight_checks() {
    if (( DRY_RUN )); then
        warn "Dry run: skipping live-ISO checks. Nothing will be changed."
        return 0
    fi
    [[ "$(id -u)" == "0" ]] || die "This script must be run as root."
    [[ -e /etc/arch-release && -x /usr/bin/pacstrap ]] \
        || die "This script must be run from the Arch Linux ISO."
    if [[ -f /.dockerenv ]] || grep -qs docker /proc/1/cgroup; then
        die "Running inside a Docker container is not supported."
    fi
    [[ ! -f /var/lib/pacman/db.lck ]] \
        || die "Pacman is locked. If pacman is not running, remove /var/lib/pacman/db.lck."
    if ! curl -fsI --max-time 10 https://archlinux.org >/dev/null 2>&1; then
        die "No internet connection. Connect first (see 'iwctl' in the README)."
    fi
}
