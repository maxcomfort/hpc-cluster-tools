#!/bin/bash
# HPC Cluster User & Group Management Functions
set -euo pipefail

HPC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_BASE_DIR="$(cd "$HPC_LIB_DIR/.." && pwd)"
CONFIG_FILE="${HPC_CLUSTER_TOOLS_CONFIG:-$SCRIPT_BASE_DIR/config/hpcclustertools.conf}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

load_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        . "$CONFIG_FILE"
    fi
}

print_header() {
    echo -e "${CYAN}"
    echo "============================================"
    echo "  User & Group Management"
    echo -e "============================================${NC}"
    echo ""
}

print_error() {
    echo -e "${RED}$1${NC}" >&2
}

print_success() {
    echo -e "${GREEN}$1${NC}"
}

print_warning() {
    echo -e "${YELLOW}$1${NC}"
}

print_info() {
    echo -e "${BLUE}$1${NC}"
}

usage() {
    print_header
    echo "Usage: $0 user <add|remove|list|sudo-add> [options]"
    echo ""
    echo "  user add [username] [--username <username>] [--group <group>] [--groups <group,...>] [--sudo] [--home <path>] [--shell <shell>] [--comment <text>]"
    echo "  user remove [username] [--username <username>] [--remove-home]"
    echo "  user list"
    echo "  user sudo-add [username] [--username <username>]"
    echo ""
    exit "${1:-0}"
}

require_root() {
    if [[ "$EUID" -ne 0 ]]; then
        print_error "This operation requires root privileges."
        exit 1
    fi
}

add_user_to_sudoers() {
    local username=""

    if [[ "${1:-}" != -* && -n "${1:-}" ]]; then
        username="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --username)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--username requires a value"
                    usage 1
                fi
                username="$2"
                shift 2
                ;;
            --help)
                usage 0
                ;;
            *)
                print_error "Unknown option: $1"
                usage 1
                ;;
        esac
    done

    require_root

    if [[ -z "$username" ]]; then
        read -rp "Username: " username || exit 1
    fi

    if ! id "$username" &>/dev/null; then
        print_error "User '$username' does not exist"
        exit 1
    fi

    local sudoers_file="/etc/sudoers.d/$username"
    if [[ -f "$sudoers_file" ]]; then
        print_warning "Sudoers entry already exists: $sudoers_file"
        return 0
    fi

    cat > "$sudoers_file" << EOF
# HPC Cluster User: $username
$username ALL=(ALL) NOPASSWD:ALL
EOF
    chmod 440 "$sudoers_file"
    print_success "Added '$username' to sudoers at $sudoers_file"
}

add_user() {
    local username=""
    local group=""
    local groups=""
    local sudo=false
    local home_dir=""
    local shell="/bin/bash"
    local comment=""
    local home_set=false
    local groups_set=false
    local shell_set=false
    local comment_set=false

    if [[ "${1:-}" != -* && -n "${1:-}" ]]; then
        username="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --username)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--username requires a value"
                    usage 1
                fi
                username="$2"
                shift 2
                ;;
            --group)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--group requires a value"
                    usage 1
                fi
                group="${2:-}"
                shift 2
                ;;
            --groups)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--groups requires a value"
                    usage 1
                fi
                groups="$2"
                groups_set=true
                shift 2
                ;;
            --sudo)
                sudo=true
                shift
                ;;
            --home)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--home requires a value"
                    usage 1
                fi
                home_dir="${2:-}"
                home_set=true
                shift 2
                ;;
            --shell)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--shell requires a value"
                    usage 1
                fi
                shell="${2:-}"
                shell_set=true
                shift 2
                ;;
            --comment)
                if [[ $# -lt 2 ]]; then
                    print_error "--comment requires a value"
                    usage 1
                fi
                comment="$2"
                comment_set=true
                shift 2
                ;;
            --help)
                usage 0
                ;;
            *)
                print_error "Unknown option: $1"
                usage 1
                ;;
        esac
    done

    require_root

    if [[ -z "$username" ]]; then
        read -rp "Username: " username || exit 1
    fi

    if [[ "$home_set" != true ]]; then
        local default_home="/home/$username"
        read -rp "Home directory [$default_home]: " home_dir || exit 1
        home_dir="${home_dir:-$default_home}"
    fi

    if [[ "$groups_set" != true ]]; then
        read -rp "Supplementary groups (comma-separated, optional): " groups || exit 1
    fi

    if [[ "$shell_set" != true ]]; then
        local prompted_shell
        read -rp "Shell [/bin/bash]: " prompted_shell || exit 1
        shell="${prompted_shell:-/bin/bash}"
    fi

    if [[ "$comment_set" != true ]]; then
        read -rp "Comment (optional): " comment || exit 1
    fi

    if [[ -z "$username" ]]; then
        print_error "Username is required"
        usage 1
    fi
    if id "$username" &>/dev/null; then
        print_warning "User '$username' already exists"
        exit 0
    fi

    if [[ -n "$group" ]] && ! getent group "$group" &>/dev/null; then
        print_error "Primary group '$group' does not exist. Create the group first."
        exit 1
    fi

    local group_name
    local -a supplementary_groups=()
    local -a raw_groups=()
    if [[ -n "$groups" ]]; then
        IFS=',' read -ra raw_groups <<< "$groups"
        for group_name in "${raw_groups[@]}"; do
            group_name="${group_name#"${group_name%%[![:space:]]*}"}"
            group_name="${group_name%"${group_name##*[![:space:]]}"}"

            if [[ -z "$group_name" ]]; then
                continue
            fi
            if ! getent group "$group_name" &>/dev/null; then
                print_error "Supplementary group '$group_name' does not exist."
                exit 1
            fi
            supplementary_groups+=("$group_name")
        done
    fi

    local useradd_args=(-m -d "$home_dir" -s "$shell")
    if [[ -n "$group" ]]; then
        useradd_args+=(-g "$group")
    fi
    if [[ ${#supplementary_groups[@]} -gt 0 ]]; then
        useradd_args+=(-G "$(IFS=','; echo "${supplementary_groups[*]}")")
    fi
    if [[ -n "$comment" ]]; then
        useradd_args+=(-c "$comment")
    fi
    useradd "${useradd_args[@]}" "$username"

    if [[ "$sudo" == true ]]; then
        add_user_to_sudoers "$username"
    fi

    print_success "User '$username' created successfully"
}

remove_user() {
    local username=""
    local remove_home=false

    if [[ "${1:-}" != -* && -n "${1:-}" ]]; then
        username="$1"
        shift
    fi

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --username)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--username requires a value"
                    usage 1
                fi
                username="$2"
                shift 2
                ;;
            --remove-home)
                remove_home=true
                shift
                ;;
            --help)
                usage 0
                ;;
            *)
                print_error "Unknown option: $1"
                usage 1
                ;;
        esac
    done

    require_root

    if [[ -z "$username" ]]; then
        read -rp "Username: " username || exit 1
    fi

    if ! id "$username" &>/dev/null; then
        print_error "User '$username' does not exist"
        exit 1
    fi

    if [[ "$remove_home" != true ]]; then
        local confirm
        read -rp "Remove $username's home directory? [y/N]: " confirm || exit 1

        if [[ "$confirm" =~ ^[Yy]$ ]]; then
            remove_home=true
        fi
    fi

    if [[ "$remove_home" == true ]]; then
        userdel -r "$username"
    else
        userdel "$username"
    fi

    rm -f "/etc/sudoers.d/$username"
    print_success "User '$username' removed successfully"
}

list_users() {
    print_header
    local users="${CLUSTER_USERS:-${allowed_users:-}}"
    if [[ -z "$users" ]]; then
        print_warning "No cluster users configured"
        return 0
    fi

    for username in ${users//,/ }; do
        if id "$username" &>/dev/null; then
            getent passwd "$username" | awk -F: '{printf "  %s (UID %s, home %s, shell %s)\n", $1, $3, $6, $7}'
        fi
    done
}

add_group() {
    local groupname="${1:-}"
    local primary_group=""
    local -a members=()

    shift 2>/dev/null || true
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --members)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--members requires a value"
                    usage 1
                fi
                local -a option_members=()
                IFS=',' read -ra option_members <<< "${2}"
                members+=("${option_members[@]}")
                shift 2
                ;;
            --primary)
                if [[ $# -lt 2 || -z "$2" ]]; then
                    print_error "--primary requires a value"
                    usage 1
                fi
                primary_group="${2:-}"
                shift 2
                ;;
            --help)
                usage 0
                ;;
            *)
                print_error "Unknown option: $1"
                usage 1
                ;;
        esac
    done

    if [[ -z "$groupname" ]]; then
        print_error "Group name is required"
        usage 1
    fi
    require_root

    if getent group "$groupname" &>/dev/null; then
        print_warning "Group '$groupname' already exists"
    else
        groupadd "$groupname"
    fi

    if [[ -n "$primary_group" ]]; then
        local primary_gid
        primary_gid=$(getent group "$primary_group" | cut -d: -f3)
        if [[ -n "$primary_gid" ]]; then
            groupmod -g "$primary_gid" "$groupname"
        fi
    fi

    for member in "${members[@]}"; do
        if id "$member" &>/dev/null; then
            gpasswd -a "$member" "$groupname"
        else
            print_warning "User '$member' does not exist, skipping"
        fi
    done

    print_success "Group '$groupname' is ready"
}

remove_group() {
    local groupname="${1:-}"

    if [[ -z "$groupname" ]]; then
        print_error "Group name is required"
        usage 1
    fi
    require_root

    if ! getent group "$groupname" &>/dev/null; then
        print_error "Group '$groupname' does not exist"
        exit 1
    fi

    groupdel "$groupname"
    print_success "Group '$groupname' removed successfully"
}

list_groups() {
    print_header
    local groups="${CLUSTER_GROUPS:-${managed_groups:-}}"
    if [[ -z "$groups" ]]; then
        print_warning "No cluster groups configured"
        return 0
    fi

    for groupname in ${groups//,/ }; do
        if getent group "$groupname" &>/dev/null; then
            getent group "$groupname" | awk -F: '{printf "  %s (GID %s, members %s)\n", $1, $3, $4}'
        fi
    done
}

export -f load_config print_header print_error print_success print_warning print_info usage require_root
export -f add_user_to_sudoers add_user remove_user list_users add_group remove_group list_groups
