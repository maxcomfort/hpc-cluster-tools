#!/bin/bash
# HPC Cluster Power Management Functions
set -euo pipefail

HPC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_BASE_DIR="$(cd "$HPC_LIB_DIR/.." && pwd)"
CONFIG_FILE="${HPC_CLUSTER_TOOLS_CONFIG:-$SCRIPT_BASE_DIR/config/hpcclustertools.conf}"

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Load configuration if it exists
load_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        . "$CONFIG_FILE"
    fi
}

print_header() {
    echo -e "${CYAN}"
    echo "============================================"
    echo "  HPC Cluster Power Management"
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
    echo "Usage: $0 <command> [options]"
    echo ""
    echo "Commands:"
    echo "  status [nodes...]      - Show power status of head and compute nodes"
    echo "  reboot <node[,node...]|range> [--force] - Reboot compute nodes"
    echo "  shutdown-compute-nodes [--force] - Gracefully shut down online SLURM nodes"
    echo "  halt [--force]         - Halt compute nodes, then the management node"
    echo ""
    exit "$@"
}

status() {
    print_header

    local requested_nodes=""
    if [[ $# -gt 0 ]]; then
        if [[ $# -eq 1 && "$1" == "all" ]]; then
            requested_nodes=""
        else
            if ! requested_nodes=$(parse_requested_nodes "$@"); then
                usage 1
            fi
        fi
    fi

    local nodes="$requested_nodes"
    local local_hostname
    local_hostname=$(hostname)

    if [[ -z "$nodes" ]]; then
        if ! nodes=$(get_all_nodes); then
            exit 1
        fi

        echo "Management Node Power Status:"
        echo "------------------------------"
        printf "  %-20s %s\n" "$local_hostname" "on (local OS running)"
        echo ""

        local compute_nodes=""
        local discovered_node
        while IFS= read -r discovered_node; do
            [[ -n "$discovered_node" ]] || continue
            if is_management_node "$discovered_node"; then
                continue
            fi
            compute_nodes+="${compute_nodes:+$'\n'}${discovered_node}"
        done <<< "$nodes"

        nodes="$compute_nodes"
    fi

    local has_compute_node=false
    local candidate
    while IFS= read -r candidate; do
        [[ -n "$candidate" ]] || continue
        if ! is_management_node "$candidate"; then
            has_compute_node=true
            break
        fi
    done <<< "$nodes"

    if [[ "$has_compute_node" == true ]] && ! type -P ssh >/dev/null 2>&1; then
        print_error "ssh not found. SSH is required to query compute nodes."
        exit 1
    fi

    if [[ "$has_compute_node" == true ]]; then
        echo "Compute Node Power Status:"
        echo "--------------------------"
    fi

    local failures=0
    local node
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if is_management_node "$node"; then
            echo "Management Node Power Status:"
            echo "------------------------------"
            printf "  %-20s %s\n" "$node" "on (local OS running)"
            echo ""
            continue
        fi

        local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
        local target="${admin_user}@${node}"

        if command ssh -o BatchMode=yes -o ConnectTimeout=5 "$target" \
            "test -r /proc/uptime" >/dev/null 2>&1; then
            printf "  %-20s %s\n" "$node" "on (SSH reachable)"
        else
            printf "  %-20s %s\n" "$node" "unknown (SSH unreachable)"
            failures=$((failures + 1))
        fi
    done <<< "$nodes"

    echo ""
    echo "Power Status Summary:"
    echo "---------------------"
    printf "  Unknown/unreachable nodes: %d\n" "$failures"

    if [[ "$failures" -gt 0 ]]; then
        exit 1
    fi

    exit 0
}


reboot() {
    local force=false
    local -a requested_nodes=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --force|-f)
                force=true
                shift
                ;;
            --help|-h)
                usage 0
                ;;
            -*)
                print_error "Unknown reboot option: $1"
                usage 1
                ;;
            *)
                local -a split_nodes=()
                IFS=',' read -ra split_nodes <<< "$1"
                requested_nodes+=("${split_nodes[@]}")
                shift
                ;;
        esac
    done

    print_header

    if [[ ${#requested_nodes[@]} -eq 0 ]]; then
        local node_input
        read -rp "Enter compute node(s), comma-separated: " node_input

        if [[ -z "$node_input" ]]; then
            print_error "At least one compute node is required"
            exit 1
        fi

        local -a split_nodes=()
        IFS=',' read -ra split_nodes <<< "$node_input"
        requested_nodes+=("${split_nodes[@]}")
    fi

    if ! type -P ssh >/dev/null 2>&1; then
        print_error "ssh not found. SSH is required to reboot compute nodes."
        exit 1
    fi

    local -a nodes=()
    local node
    for node in "${requested_nodes[@]}"; do
        node="${node#"${node%%[![:space:]]*}"}"
        node="${node%"${node##*[![:space:]]}"}"

        if [[ -z "$node" ]]; then
            continue
        fi

        if [[ "$node" =~ ^([A-Za-z0-9._-]+)\[([0-9]+)-([0-9]+)\]$ ]]; then
            local prefix="${BASH_REMATCH[1]}"
            local start="${BASH_REMATCH[2]}"
            local end="${BASH_REMATCH[3]}"
            local width="${#start}"
            local start_digits="$start"
            local end_digits="$end"

            while [[ ${#start_digits} -gt 1 && "$start_digits" == 0* ]]; do
                start_digits="${start_digits#0}"
            done
            while [[ ${#end_digits} -gt 1 && "$end_digits" == 0* ]]; do
                end_digits="${end_digits#0}"
            done

            local start_decimal=$((start_digits))
            local end_decimal=$((end_digits))

            if [[ "$start_decimal" -gt "$end_decimal" ]]; then
                print_error "Invalid node range: $node (start exceeds end)"
                exit 1
            fi

            local index
            for ((index = start_decimal; index <= end_decimal; index++)); do
                local expanded_node="${prefix}$(printf "%0${width}d" "$index")"

                if is_management_node "$expanded_node"; then
                    print_error "The management/head node cannot be rebooted: $expanded_node"
                    exit 1
                fi

                nodes+=("$expanded_node")
            done
            continue
        fi

        if [[ ! "$node" =~ ^[A-Za-z0-9._-]+$ ]]; then
            print_error "Invalid compute node name: $node"
            exit 1
        fi

        if is_management_node "$node"; then
            print_error "The management/head node cannot be rebooted: $node"
            exit 1
        fi

        nodes+=("$node")
    done

    if [[ ${#nodes[@]} -eq 0 ]]; then
        print_error "At least one compute node is required"
        exit 1
    fi

    echo "Compute nodes to reboot:"
    printf '  %s\n' "${nodes[@]}"
    echo ""

    if [[ "$force" != true ]]; then
        print_warning "WARNING: This will reboot every listed compute node."
        print_warning "All running jobs on those nodes may be terminated."
        echo ""

        local confirm
        read -rp "Reboot all listed compute nodes? [y/N]: " confirm

        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            print_info "Reboot cancelled."
            exit 0
        fi
    else
        print_warning "Force mode enabled - no confirmation will be requested"
    fi

    local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
    local target failures=0
    for node in "${nodes[@]}"; do
        target="${admin_user}@${node}"
        print_info "Rebooting $node..."

        if command ssh -o BatchMode=yes -o ConnectTimeout=10 "$target" \
            "sudo -n reboot now"; then
            print_success "Reboot requested for $node"
        else
            print_error "Failed to reboot $node"
            failures=$((failures + 1))
        fi
    done

    if [[ "$failures" -gt 0 ]]; then
        print_error "$failures compute node reboot(s) failed"
        exit 1
    fi

    print_success "Reboot requested for all listed compute nodes"
    exit 0
}


get_online_nodes() {
    if ! type -P sinfo >/dev/null 2>&1; then
        print_error "sinfo not found. SLURM is required to discover compute nodes."
        return 1
    fi

    local nodes
    if ! nodes=$(command sinfo --noheader --Node --states=idle,alloc,mix,comp,drain --format=%N 2>/dev/null); then
        print_error "Unable to query online SLURM nodes."
        return 1
    fi

    printf '%s\n' "$nodes" |
        sed '/^[[:space:]]*$/d' |
        sort -u
}

get_all_nodes() {
    local nodes=""

    if type -P sinfo >/dev/null 2>&1; then
        if nodes=$(command sinfo --noheader --Node --format=%N 2>/dev/null); then
            parse_requested_nodes "${nodes//$'\n'/,}" | sort -u
            return 0
        fi
    fi

    if [[ -n "${HPC_CLUSTER_NODES:-}" ]]; then
        parse_requested_nodes "$HPC_CLUSTER_NODES" | sort -u
        return 0
    fi

    print_error "Unable to discover nodes. Configure HPC_CLUSTER_NODES or install/query SLURM."
    return 1
}

parse_requested_nodes() {
    local requested_node
    local -a split_nodes=()

    for requested_node in "$@"; do
        IFS=',' read -ra split_nodes <<< "$requested_node"

        local node
        for node in "${split_nodes[@]}"; do
            node="${node#"${node%%[![:space:]]*}"}"
            node="${node%"${node##*[![:space:]]}"}"

            [[ -n "$node" ]] || continue

            if [[ "$node" =~ ^([A-Za-z0-9._-]+)\[([0-9]+)-([0-9]+)\]$ ]]; then
                local prefix="${BASH_REMATCH[1]}"
                local start="${BASH_REMATCH[2]}"
                local end="${BASH_REMATCH[3]}"
                local width="${#start}"
                local start_digits="$start"
                local end_digits="$end"

                while [[ ${#start_digits} -gt 1 && "$start_digits" == 0* ]]; do
                    start_digits="${start_digits#0}"
                done
                while [[ ${#end_digits} -gt 1 && "$end_digits" == 0* ]]; do
                    end_digits="${end_digits#0}"
                done

                local start_decimal=$((start_digits))
                local end_decimal=$((end_digits))

                if [[ "$start_decimal" -gt "$end_decimal" ]]; then
                    print_error "Invalid node range: $node (start exceeds end)"
                    return 1
                fi

                local index
                for ((index = start_decimal; index <= end_decimal; index++)); do
                    printf '%s\n' "${prefix}$(printf "%0${width}d" "$index")"
                done
                continue
            fi

            if [[ ! "$node" =~ ^[A-Za-z0-9._-]+$ ]]; then
                print_error "Invalid node name: $node"
                return 1
            fi

            printf '%s\n' "$node"
        done
    done
}

is_management_node() {
    local node="${1:-}"
    local local_hostname head_host
    local_hostname=$(hostname)
    head_host="${HPC_CLUSTER_HOST:-}"

    local node_short="${node%%.*}"
    local local_short="${local_hostname%%.*}"
    local head_short="${head_host%%.*}"

    case "${node,,}" in
        localhost|localhost.localdomain|${local_hostname,,}|${local_short,,}|${head_host,,}|${head_short,,})
            return 0
            ;;
    esac

    if [[ "${node_short,,}" == "${local_short,,}" ||
          "${node_short,,}" == "${head_short,,}" ]]; then
        return 0
    fi

    return 1
}

shutdown-compute-nodes() {
    local force=false

    while [[ $# -gt 0 ]]; do
        case "$1" in
            --force|-f)
                force=true
                shift
                ;;
            *)
                print_error "Unknown shutdown-compute-nodes option: $1"
                usage 1
                ;;
        esac
    done

    print_header

    if ! type -P ssh >/dev/null 2>&1; then
        print_error "ssh not found. SSH is required to shut down compute nodes."
        exit 1
    fi

    local nodes
    if ! nodes=$(get_online_nodes); then
        exit 1
    fi

    if [[ -z "$nodes" ]]; then
        print_warning "No online SLURM compute nodes found."
        exit 0
    fi

    local compute_nodes="" excluded_nodes=""
    local node
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if is_management_node "$node"; then
            excluded_nodes+="${excluded_nodes:+$'\n'}${node}"
        else
            compute_nodes+="${compute_nodes:+$'\n'}${node}"
        fi
    done <<< "$nodes"

    if [[ -n "$excluded_nodes" ]]; then
        echo "Excluded management/head node(s):"
        printf '%s\n' "$excluded_nodes" | sed 's/^/  /'
        echo ""
    fi

    if [[ -z "$compute_nodes" ]]; then
        print_warning "No online compute nodes remain after excluding the management/head node."
        exit 0
    fi

    echo "Online compute nodes:"
    printf '%s\n' "$compute_nodes" | sed 's/^/  /'
    echo ""

    if [[ "$force" != true ]]; then
        print_warning "WARNING: This will shut down every listed compute node."
        print_warning "All running jobs on those nodes may be terminated."
        echo ""

        local confirm
        read -rp "Gracefully shut down all listed compute nodes? [y/N]: " confirm

        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            print_info "Shutdown cancelled."
            exit 0
        fi
    else
        print_warning "Force mode enabled - no confirmation will be requested"
    fi

    local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
    local target failures=0
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if [[ ! "$node" =~ ^[A-Za-z0-9._-]+$ ]]; then
            print_error "Invalid SLURM node name: $node"
            failures=$((failures + 1))
            continue
        fi

        target="${admin_user}@${node}"
        print_info "Shutting down $node..."

        if command ssh -o BatchMode=yes -o ConnectTimeout=10 "$target" \
            "sudo -n shutdown -h now"; then
            print_success "Shutdown requested for $node"
        else
            print_error "Failed to shut down $node"
            failures=$((failures + 1))
        fi
    done <<< "$compute_nodes"

    if [[ "$failures" -gt 0 ]]; then
        print_error "$failures compute node shutdown(s) failed"
        exit 1
    fi

    print_success "Shutdown requested for all online compute nodes"
}

halt() {
    local force="${1:-false}"

    if [[ "$force" != false && "$force" != "--force" && "$force" != "-f" ]]; then
        print_error "Unknown halt option: $force"
        usage 1
    fi

    print_header

    if [[ $EUID -ne 0 ]]; then
        print_error "This operation requires root privileges."
        print_info "Run: sudo $0 halt [--force]"
        exit 1
    fi

    if ! type -P ssh >/dev/null 2>&1; then
        print_error "ssh not found. SSH is required to halt compute nodes."
        exit 1
    fi

    local nodes
    if ! nodes=$(get_online_nodes); then
        exit 1
    fi

    local compute_nodes="" excluded_nodes=""
    local node
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if is_management_node "$node"; then
            excluded_nodes+="${excluded_nodes:+$'\n'}${node}"
        else
            compute_nodes+="${compute_nodes:+$'\n'}${node}"
        fi
    done <<< "$nodes"

    if [[ -n "$excluded_nodes" ]]; then
        echo "Excluded management/head node(s):"
        printf '%s\n' "$excluded_nodes" | sed 's/^/  /'
        echo ""
    fi

    if [[ -z "$compute_nodes" ]]; then
        print_warning "No online compute nodes remain after excluding the management/head node."
        exit 0
    fi

    echo "Online compute nodes:"
    printf '%s\n' "$compute_nodes" | sed 's/^/  /'
    echo ""

    local confirm
    if [[ "$force" == false ]]; then
        read -rp "HALT all listed compute nodes? [y/N]: " confirm

        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            print_info "Halt cancelled before compute nodes were halted."
            exit 0
        fi
    else
        print_warning "Force mode enabled - no confirmation will be requested"
    fi

    local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
    local target failures=0
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if [[ ! "$node" =~ ^[A-Za-z0-9._-]+$ ]]; then
            print_error "Invalid SLURM node name: $node"
            failures=$((failures + 1))
            continue
        fi

        target="${admin_user}@${node}"
        print_info "Halting $node..."

        if command ssh -o BatchMode=yes -o ConnectTimeout=10 "$target" \
            "sudo -n halt now"; then
            print_success "Halt requested for $node"
        else
            print_error "Failed to halt $node"
            failures=$((failures + 1))
        fi
    done <<< "$compute_nodes"

    if [[ "$failures" -gt 0 ]]; then
        print_error "$failures compute node halt(s) failed; management node was not halted"
        exit 1
    fi

    if [[ "$force" == false ]]; then
        read -rp "HALT the management node now? [y/N]: " confirm

        if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
            print_info "Compute nodes were halted, but the management node was not."
            exit 0
        fi
    fi

    print_warning "Initiating management-node halt..."
    sleep 2
    command halt now

    print_error "Error during management-node halt."
    exit 1
}

# Export all functions for sourcing by main script
export -f load_config print_header print_error print_success print_warning print_info usage status reboot get_online_nodes get_all_nodes parse_requested_nodes is_management_node shutdown-compute-nodes halt
