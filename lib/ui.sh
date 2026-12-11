# shellcheck shell=bash
# Prompt helpers. All of them work under 'set -Eeuo pipefail'.

# Arrow-key menu. The chosen index is stored in SELECTED.
# An optional starting index can be given with: select_option -s N opt1 opt2 ...
select_option() {
    local selected=0
    if [[ "${1:-}" == "-s" ]]; then
        selected=$2
        shift 2
    fi
    local options=("$@")
    local num_options=${#options[@]}
    local first=1
    local key=""

    (( selected < num_options )) || selected=0

    while true; do
        if (( first )); then
            echo "Use the arrow keys and Enter to choose:"
            first=0
        else
            # Move the cursor back up to redraw the menu in place
            printf '\033[%dA' "$num_options"
        fi
        local i
        for i in "${!options[@]}"; do
            if (( i == selected )); then
                printf '\033[2K%s> %s%s\n' "${C_BOLD}" "${options[$i]}" "${C_RESET}"
            else
                printf '\033[2K  %s\n' "${options[$i]}"
            fi
        done

        key=""
        read -rsn1 key || true
        case $key in
            $'\x1b')
                read -rsn2 -t 0.1 key || true
                case $key in
                    '[A') selected=$(( (selected - 1 + num_options) % num_options ));;
                    '[B') selected=$(( (selected + 1) % num_options ));;
                esac
                ;;
            k) selected=$(( (selected - 1 + num_options) % num_options ));;
            j) selected=$(( (selected + 1) % num_options ));;
            '') break;;
        esac
    done

    SELECTED=$selected
}

# Index of a value in a list, for starting a menu on the current choice.
index_of() {
    local needle=$1; shift
    local i=0 item
    for item in "$@"; do
        if [[ "$item" == "$needle" ]]; then
            echo "$i"
            return 0
        fi
        i=$((i + 1))
    done
    echo 0
}

# Ask for a password twice and store it in the variable named by $1.
ask_password() {
    local var_name=$1 label=$2 pass1 pass2
    while true; do
        read -rs -p "Enter ${label}: " pass1
        echo
        read -rs -p "Re-enter ${label}: " pass2
        echo
        if [[ -z "$pass1" ]]; then
            echo "The ${label} cannot be empty."
        elif [[ "$pass1" != "$pass2" ]]; then
            echo "The passwords do not match."
        else
            break
        fi
    done
    printf -v "$var_name" '%s' "$pass1"
}

# Yes/No menu. Returns 0 for Yes.
ask_yes_no() {
    local question=$1 default=${2:-yes}
    echo "$question"
    local start=0
    [[ "$default" == "no" ]] && start=1
    select_option -s "$start" "Yes" "No"
    (( SELECTED == 0 ))
}
