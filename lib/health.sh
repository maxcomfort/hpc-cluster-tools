#!/bin/bash
# HPC Cluster Health Monitoring Functions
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
    echo "  HPC Cluster Health Monitoring"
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
    echo "  check                 - Check cluster health"
    echo "  status                - Show node statuses"
    echo "  slurm                 - Check SLURM health"
    echo "  cpu [nodes...]        - Check CPU/load on selected or all nodes"
    echo "  mem [nodes...]        - Check memory on selected or all nodes"
    echo "  disk [nodes...] [path] - Check disk usage on selected or all nodes"
    echo "  kernel [nodes...]     - Check kernel info on selected or all nodes"
    echo "  uptime [nodes...]     - Show uptime on selected or all nodes"
    echo ""
    exit "$@"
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

is_management_node() {
    local node="${1:-}"
    local local_hostname
    local head_host="${HPC_CLUSTER_HOST:-}"

    local_hostname=$(hostname)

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

run_remote_health_command() {
    local node="${1:-}"
    local command="${2:-}"
    shift 2

    if [[ -z "$node" || -z "$command" ]]; then
        print_error "A node and health command are required."
        return 1
    fi

    if [[ ! "$node" =~ ^[A-Za-z0-9._-]+$ ]]; then
        print_error "Invalid compute node name: $node"
        return 1
    fi

    local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
    local remote_command
    printf -v remote_command '%q ' clstools health "${command}-local" "$@"

    command ssh -o BatchMode=yes -o ConnectTimeout=10 "${admin_user}@${node}" \
        "$remote_command"
}

run_cluster_health_command() {
    local command="${1:-}"
    local requested_nodes="${2:-}"
    shift 2 || true

    if [[ -z "$command" ]]; then
        print_error "A health command is required."
        return 1
    fi

    local local_function="${command}_local"
    if ! declare -F "$local_function" >/dev/null; then
        print_error "Unknown local health command: $command"
        return 1
    fi

    local overall_status="HEALTHY"
    local nodes="$requested_nodes"

    if [[ -z "$nodes" ]]; then
        local local_hostname
        local_hostname=$(hostname)

        echo "Head Node $command Status: $local_hostname"
        echo "--------------------------------"
        echo ""
        if "$local_function" "$@"; then
            print_success "Head node $command check passed"
        else
            print_error "Head node $command check failed"
            overall_status="CRITICAL"
        fi

        echo ""

        if ! nodes=$(get_online_nodes); then
            print_error "Unable to discover compute nodes with SLURM."
            return 1
        fi

        local compute_nodes=""
        local node
        while IFS= read -r node; do
            [[ -n "$node" ]] || continue

            if is_management_node "$node"; then
                continue
            fi

            compute_nodes+="${compute_nodes:+$'\n'}${node}"
        done <<< "$nodes"

        if [[ -z "$compute_nodes" ]]; then
            print_warning "No online compute nodes found."
            echo ""
        else
            nodes="$compute_nodes"
        fi
    fi

    local failures=0
    local node
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if is_management_node "$node"; then
            echo "Head Node $command Status: $node"
            echo "--------------------------------"
            echo ""
            if "$local_function" "$@"; then
                print_success "Head node $command check passed"
            else
                print_error "Head node $command check failed"
                failures=$((failures + 1))
                overall_status="CRITICAL"
            fi
        else
            echo "Compute Node $command Status: $node"
            echo "--------------------------------"
            echo ""
            if run_remote_health_command "$node" "$command" "$@"; then
                print_success "Compute node $node $command check passed"
            else
                print_error "Compute node $node $command check failed"
                failures=$((failures + 1))
                overall_status="CRITICAL"
            fi
        fi

        echo ""
    done <<< "$nodes"

    if [[ "$failures" -gt 0 ]]; then
        print_error "$failures node $command check(s) failed"
    fi

    echo "Cluster $command Summary: $overall_status"
    if [[ "$overall_status" != "HEALTHY" ]]; then
        return 1
    fi

    return 0
}

cpu_local() {
    local load_one load_five load_fifteen cpu_count
    local uptime_output

    if ! uptime_output=$(command uptime 2>/dev/null); then
        print_error "Unable to read CPU load."
        return 1
    fi

    read -r load_one load_five load_fifteen < <(
        awk -F'load average:' '{print $2}' <<< "$uptime_output" |
            tr ',' ' '
    )
    cpu_count=$(command nproc 2>/dev/null || printf '1')

    echo "CPU Status:"
    echo "-----------"
    printf "  CPU count:        %s\n" "$cpu_count"
    printf "  Load average:     %s, %s, %s\n" "$load_one" "$load_five" "$load_fifteen"

    if awk -v load_value="$load_one" -v cpus="$cpu_count" \
        'BEGIN { exit !(load_value > cpus) }'; then
        print_warning "  Load is above the available CPU count."
        return 1
    fi

    print_success "  CPU load is within available capacity."
    return 0
}

mem_local() {
    local mem_total mem_available mem_used mem_percent swap_total swap_free swap_percent

    if [[ ! -r /proc/meminfo ]]; then
        print_error "Unable to read /proc/meminfo."
        return 1
    fi

    mem_total=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)
    mem_available=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
    swap_total=$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)
    swap_free=$(awk '/^SwapFree:/ {print $2}' /proc/meminfo)

    if [[ -z "$mem_total" || -z "$mem_available" ]]; then
        print_error "Memory totals are unavailable."
        return 1
    fi

    mem_used=$((mem_total - mem_available))
    mem_percent=$((mem_used * 100 / mem_total))

    echo "Memory Status:"
    echo "--------------"
    printf "  Memory used:      %s%% (%s KiB of %s KiB)\n" \
        "$mem_percent" "$mem_used" "$mem_total"

    if [[ "$swap_total" -gt 0 ]]; then
        swap_percent=$((swap_free * 100 / swap_total))
        printf "  Swap available:   %s%% (%s KiB of %s KiB)\n" \
            "$swap_percent" "$swap_free" "$swap_total"
    else
        echo "  Swap available:   none"
    fi

    if [[ "$mem_percent" -gt 95 ]]; then
        print_error "  Memory usage is critical."
        return 1
    fi
    if [[ "$mem_percent" -gt 80 ]]; then
        print_warning "  Memory usage is high."
        return 1
    fi

    print_success "  Memory usage is healthy."
    return 0
}

disk_local() {
    local path="${1:-/}"
    local filesystem size used available percent mount_point

    if [[ ! "$path" =~ ^/[A-Za-z0-9._/-]*$ ]]; then
        print_error "Invalid disk path: $path"
        return 1
    fi

    if ! read -r filesystem size used available percent mount_point < <(
        command df -Pk "$path" 2>/dev/null | tail -n 1
    ); then
        print_error "Unable to read disk usage for $path."
        return 1
    fi

    if [[ -z "$filesystem" || -z "$percent" ]]; then
        print_error "Disk usage is unavailable for $path."
        return 1
    fi

    percent="${percent%\%}"

    echo "Disk Status:"
    echo "------------"
    printf "  Path:             %s\n" "$path"
    printf "  Filesystem:       %s\n" "$filesystem"
    printf "  Mount point:      %s\n" "$mount_point"
    printf "  Usage:            %s%% (%s KiB of %s KiB)\n" \
        "$percent" "$used" "$size"

    if [[ "$percent" =~ ^[0-9]+$ ]] && [[ "$percent" -gt 95 ]]; then
        print_error "  Disk usage is critical."
        return 1
    fi
    if [[ "$percent" =~ ^[0-9]+$ ]] && [[ "$percent" -gt 85 ]]; then
        print_warning "  Disk usage is high."
        return 1
    fi

    print_success "  Disk usage is healthy."
    return 0
}

check_local() {
    
    local overall_status="HEALTHY"
    
    # Check 1: Basic system health - uptime and load
    if command uptime | grep -q "load average"; then
        local load_avg uptime_time
        load_avg=$(command uptime | grep -oP 'load average: \K[0-9.]+' | head -1)
        uptime_time=$(command uptime | grep -oP 'up\s+\d+\s+week|up\s+\d+\s+day|up\s+\d+\s+hour' || echo "recent")
        
        print_info "✓ System: Up $uptime_time, Load: $load_avg"
    else
        print_warning "⚠ Unable to determine system status"
        overall_status="WARNING"
    fi
    
    # Check 2: Memory usage
    local mem_total mem_free swap_total mem_percent
    if [[ -f /proc/meminfo ]]; then
        mem_total=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)
        mem_free=$(awk '/^MemFree:/ {print $2}' /proc/meminfo)
        swap_total=$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)
        
        local swap_percent=0
        if [[ "$swap_total" -gt 0 ]] 2>/dev/null; then
            local swap_free
            swap_free=$(awk '/^SwapFree:/ {print $2}' /proc/meminfo)
            swap_percent=$((swap_free * 100 / swap_total))
            
            if [[ "$swap_percent" -lt 10 ]]; then
                print_warning "⚠ Swap is almost full"
                overall_status="WARNING"
            else
                print_success "✓ Memory OK (swap available: ${swap_percent}%)"
            fi
        else
            mem_percent=$(( (mem_total * 100 - mem_free) / mem_total ))
            
            if [[ "$mem_percent" -gt 95 ]]; then
                print_error "⚠ Memory critical: ${mem_percent}% used"
                overall_status="CRITICAL"
            elif [[ "$mem_percent" -gt 80 ]]; then
                print_warning "⚠ Memory high: ${mem_percent}% used"
                overall_status="WARNING"
            else
                print_success "✓ Memory OK: ${mem_percent}% used (no swap)"
            fi
        fi
    else
        print_info "ℹ Cannot check memory (/proc/meminfo not available)"
    fi
    
    # Check 3: Disk usage on / (var)
    local disk_usage
    if [[ -d /var/log ]]; then
        disk_usage=$(df -h / | tail -1 | awk '{print $5}' | tr -d '%')
        
        if [[ "$disk_usage" -gt 95 ]]; then
            print_error "⚠ Disk critical: ${disk_usage}% used on / (var)"
            overall_status="CRITICAL"
        elif [[ "$disk_usage" -gt 85 ]]; then
            print_warning "⚠ Disk high: ${disk_usage}% used on / (var)"
            overall_status="WARNING"
        else
            local disk_size mount_point
            disk_size=$(df -h / | tail -1 | awk '{print $2}')
            mount_point=$(df / | tail -1 | awk '{print $6}')
            print_success "✓ Disk OK: ${disk_usage}% used on $mount_point ($disk_size)"
        fi
    else
        print_warning "✗ Cannot check disk usage"
        overall_status="WARNING"
    fi
    
    # Show mounted filesystems summary
    echo ""
    local mount_line_count fs_count critical_fs high_fs ok_fs
    mount_line_count=$(df -h 2>/dev/null | tail -n +2 | wc -l)
    fs_count=$((mount_line_count - 1))  # Subtract header line
    
    if [[ "$fs_count" -gt 0 ]]; then
        echo "Filesystem Status:"
        echo "------------------"
        local i=1
        while read -r line; do
            ((i++)) || true
            local mount usage
            mount=$(echo "$line" | awk '{print $6}')
            usage=$(echo "$line" | awk '{print $5}' | tr -d '%')
            
            if [[ "$usage" =~ ^[0-9]+$ ]]; then
                if [[ "$usage" -gt 95 ]]; then
                    print_error "  (!) Critical: ${usage}% on $mount"
                    overall_status="CRITICAL"
                elif [[ "$usage" -gt 85 ]]; then
                    print_warning "  (?) High: ${usage}% on $mount"
                    overall_status="WARNING"
                else
                    print_info "  [OK] ${usage}% on $mount"
                fi
            fi
        done < <(df -h 2>/dev/null | tail -n +2)
    fi
    
    echo ""
    
    # Check 4: SLURM status (if installed)
    if command -v sinfo &>/dev/null; then
        local node_states active_nodes state_counts
        node_states=$(sinfo -H 2>/dev/null || echo "unknown")
        
        if [[ "$node_states" == *"idle, mix"* ]] || [[ "$node_states" == *"idle,mix"* ]]; then
            active_nodes=$(sinfo -HN 2>/dev/null | grep -c '^' || echo "0")
            
            if [[ "$active_nodes" -eq 0 ]]; then
                print_warning "⚠ SLURM: No allocated nodes (cluster idle)"
                overall_status="WARNING"
            else
                print_success "✓ SLURM: $active_nodes active nodes, states: idle,mix"
            fi
            
            # Check for any failed nodes
            state_counts=$(sinfo -HN 2>/dev/null | sort | uniq -c || true)
            
            if echo "$state_counts" | grep -qv "idle"; then
                print_warning "⚠ SLURM: Non-idle states present:"
                echo "$state_counts" | grep -v "idle" | while read line; do
                    local count state
                    count=$(echo "$line" | awk '{print $1}')
                    state=$(echo "$line" | awk '{print $2}')
                    
                    case "$state" in
                        alloc|complet) print_info "    - $count node(s) allocated/completed" ;;
                        fail|down) print_error "    - $count node(s) $state (ISSUE)" ;;
                        *) print_warning "    - $count node(s) in state '$state'" ;;
                    esac
                done
            fi
        elif [[ "$node_states" == *"fail"* ]] || [[ "$node_states" == *"down"* ]]; then
            print_error "✗ SLURM: No active SLURM nodes (all failed/down)"
            overall_status="CRITICAL"
        fi
    else
        print_info "ℹ SLURM not installed or not in PATH"
    fi
    
    echo ""
    echo "Health Summary: $overall_status"
    
    # Show top resource consumers if healthy
    if [[ "$overall_status" == "HEALTHY" ]]; then
        local cpu_users mem_users
        
        echo ""
        echo "Top Resource Consumers:"
        echo "-----------------------"
        
        if [[ -n "$(ps -eo pid,user,%cpu --sort=-%cpu 2>/dev/null | head -5)" ]]; then
            echo ""
            echo "CPU Usage (top 5):"
            ps -eo pid,user,%cpu --sort=-%cpu 2>/dev/null | head -5 | while read line; do
                local cpu pid user
                cpu=$(echo "$line" | awk '{print $3}')
                pid=$(echo "$line" | awk '{print $1}')
                user=$(echo "$line" | awk '{print $2}')
                printf "  %-8s %-6s %s\n" "${cpu:0:4}%" "$pid" "$user"
            done
        fi
        
        if [[ -n "$(ps -eo pid,user,%mem --sort=-%mem 2>/dev/null | head -5)" ]]; then
            echo ""
            echo "Memory Usage (top 5):"
            ps -eo pid,user,%mem --sort=-%mem 2>/dev/null | head -5 | while read line; do
                local mem pid user
                mem=$(echo "$line" | awk '{print $3}')
                pid=$(echo "$line" | awk '{print $1}')
                user=$(echo "$line" | awk '{print $2}')
                printf "  %-8s %-6s %s\n" "${mem:0:4}%" "$pid" "$user"
            done
        fi
    fi
    
    echo ""
    
    if [[ "$overall_status" != "HEALTHY" ]]; then
        print_warning "Issues found - $overall_status"
        exit 1
    else
        print_success "All checks passed!"
        exit 0
    fi
}

check-local() {
    check_local
}

cpu() {
    local requested_nodes=""
    if [[ $# -gt 0 ]]; then
        if ! requested_nodes=$(parse_requested_nodes "$@"); then
            usage 1
        fi
    fi

    run_cluster_health_command cpu "$requested_nodes"
}

cpu-local() {
    cpu_local
}

mem() {
    local requested_nodes=""
    if [[ $# -gt 0 ]]; then
        if ! requested_nodes=$(parse_requested_nodes "$@"); then
            usage 1
        fi
    fi

    run_cluster_health_command mem "$requested_nodes"
}

mem-local() {
    mem_local
}

disk() {
    local requested_nodes=""
    local path="/"
    local -a node_arguments=()

    while [[ $# -gt 0 ]]; do
        if [[ "$1" == /* ]]; then
            path="$1"
            shift
            break
        fi
        node_arguments+=("$1")
        shift
    done

    if [[ $# -gt 0 ]]; then
        print_error "disk accepts node names followed by an optional path."
        usage 1
    fi

    if [[ ${#node_arguments[@]} -gt 0 ]]; then
        if ! requested_nodes=$(parse_requested_nodes "${node_arguments[@]}"); then
            usage 1
        fi
    fi

    run_cluster_health_command disk "$requested_nodes" "$path"
}

disk-local() {
    disk_local "$@"
}

check() {
    print_header

    local overall_status="HEALTHY"
    local local_hostname
    local_hostname=$(hostname)

    echo "Head Node Health: $local_hostname"
    echo "--------------------------------"
    echo ""

    if (check_local); then
        print_success "Head node health check passed"
    else
        print_error "Head node health check failed"
        overall_status="CRITICAL"
    fi

    echo ""

    if ! type -P ssh >/dev/null 2>&1; then
        print_error "ssh not found. SSH is required to check compute nodes."
        exit 1
    fi

    local nodes
    if ! nodes=$(get_online_nodes); then
        print_warning "No compute-node health could be checked because SLURM discovery failed."
        exit 1
    fi

    local compute_nodes=""
    local node
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if is_management_node "$node"; then
            continue
        fi

        compute_nodes+="${compute_nodes:+$'\n'}${node}"
    done <<< "$nodes"

    if [[ -z "$compute_nodes" ]]; then
        print_warning "No online compute nodes found."
        if [[ "$overall_status" == "HEALTHY" ]]; then
            overall_status="WARNING"
        fi
    else
        local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
        local target failures=0

        while IFS= read -r node; do
            [[ -n "$node" ]] || continue

            echo "Compute Node Health: $node"
            echo "--------------------------------"
            echo ""

            target="${admin_user}@${node}"
            if command ssh -o BatchMode=yes -o ConnectTimeout=10 "$target" \
                "clstools health check-local"; then
                print_success "Compute node $node health check passed"
            else
                print_error "Compute node $node health check failed"
                failures=$((failures + 1))
                overall_status="CRITICAL"
            fi

            echo ""
        done <<< "$compute_nodes"

        if [[ "$failures" -gt 0 ]]; then
            print_error "$failures compute node health check(s) failed"
        fi
    fi

    echo "Cluster Health Summary: $overall_status"

    if [[ "$overall_status" != "HEALTHY" ]]; then
        exit 1
    fi

    exit 0
}


status() {
    print_header
    
    local node_count total_idle alloc_nodes down_nodes pending_nodes fail_nodes
    node_count=$(sinfo -HN 2>/dev/null | grep -c '^' || true)
    
    # Count by state
    total_idle=$(sinfo -H 2>/dev/null | grep -c "idle" || true)
    alloc_nodes=$(sinfo -H 2>/dev/null | grep -c "alloc" || true)
    down_nodes=$(sinfo -H 2>/dev/null | grep -c "down" || true)
    pending_nodes=$(sinfo -H 2>/dev/null | grep -c "pending" || true)
    fail_nodes=$(sinfo -H 2>/dev/null | grep -c "fail" || true)
    
    echo "Node Status Summary:"
    echo "---------------------"
    echo ""
    printf "Total Nodes: %-4d " "$node_count"
    printf "Allocated:  %-4d " "$alloc_nodes"
    printf "Idle:       %-4d " "$total_idle"
    printf "Down:       %-4d " "$down_nodes"
    printf "Failed:     %-4d " "$fail_nodes"
    echo ""
    echo ""
    
    # Show detailed status table
    echo "Node Details:"
    echo "-------------"
    sinfo -H --sort=Nodes 2>/dev/null || echo "(no data available)"
    
    echo ""
}


slurm() {
    print_header
    
    local node_count active_nodes partition_info
    
    # Count nodes
    if command -v sinfo &>/dev/null; then
        node_count=$(sinfo -HN 2>/dev/null | grep -c '^' || echo "0")
    else
        print_warning "SLURM not found. Cannot check SLURM status."
        exit 1
    fi
    
    # Get active (allocated) nodes
    active_nodes=$(sinfo -H --state=alloc,complet 2>/dev/null | wc -l || echo "0")
    
    echo "SLURM Cluster Status:"
    echo "---------------------"
    echo ""
    printf "Total Nodes:     %-4d " "$node_count"
    printf "Active (Alloc):  %-4d " "$active_nodes"
    echo ""
    echo ""
    
    # Show partition info if available
    partition_info=$(sinfo -p 2>/dev/null | tail -n +2 || true)
    
    if [[ -n "$partition_info" ]]; then
        echo "Partitions:"
        echo "-----------"
        echo ""
        while IFS= read -r line; do
            local partition_name state node_count default_ppn
            partition_name=$(echo "$line" | awk '{print $1}')
            state=$(echo "$line" | awk '{print $3}' | tr '[:upper:]' '[:lower:]')
            node_count=$(echo "$line" | awk '{print $5}')
            default_ppn=$(echo "$line" | awk '{print $6}')
            
            local status_icon="["
            case "$state" in
                alloc) status_icon="[";; idle|idlemix) status_icon="[ ";; *) status_icon="(!";; esac
            status_icon+="${state:0:1}" "] "
            
            printf "  %-16s %-8s %d node(s) (ppn=%s)%s\n" "$partition_name" "$state" "$node_count" "$default_ppn" "$status_icon"
        done <<< "$(sinfo -p 2>/dev/null | tail -n +2)"
        
        echo ""
    fi
    
    # Show SLURM version
    echo "SLURM Version:"
    echo "--------------"
    sinfo --version 2>/dev/null || scontrol version 2>/dev/null || print_error "Cannot determine SLURM version"
    
    echo ""
}


kernel_local() {
    local kernel_version hostname os_type
    hostname=$(hostname)
    kernel_version=$(uname -r)
    
    if [[ -f /proc/version ]]; then
        os_type=$(awk '/^Linux/ {print $3}' /proc/version)
    else
        kernel_version="unknown"
        os_type="unknown"
    fi
    
    echo "Kernel Information:"
    echo "-------------------"
    echo ""
    printf "Hostname:     %-20s\n" "$hostname"
    printf "OS Type:      %-20s\n" "$os_type"
    printf "Kernel Ver:   %-15s\n" "$kernel_version"
    
    # Show kernel parameters relevant to HPC
    echo ""
    echo "HPC-Relevant Kernel Parameters:"
    echo "-------------------------------"
    
    if command -v sysctl &>/dev/null; then
        local vm_overcommit swappiness cpu_governor
        
        echo "VM Tuning:"
        echo ""
        
        # Check vm.overcommit_memory
        vm_overcommit=$(sysctl -n vm.overcommit_memory 2>/dev/null || echo "unknown")
        if [[ "$vm_overcommit" == "1" ]]; then
            print_info "  vm.overcommit_memory = $vm_overcommit (always allow overcommit)"
        else
            print_warning "  vm.overcommit_memory = $vm_overcommit (may cause OOM for large jobs)"
        fi
        
        # Check swappiness
        local swappiness
        swappiness=$(sysctl -n vm.swappiness 2>/dev/null || echo "unknown")
        if [[ "$swappiness" == "0" ]]; then
            print_info "  vm.swappiness = $swappiness (prefer RAM over swap)"
        else
            print_warning "  vm.swappiness = $swappiness (may cause unnecessary swapping)"
        fi
        
        # Show CPU governor if available
        if command -v cpufreq-info &>/dev/null; then
            local cpu_governor
            cpu_governor=$(cpufreq-info | grep "current governing policy:" || true)
            
            if [[ -n "$cpu_governor" ]]; then
                local governor_name
                governor_name=$(echo "$cpu_governor" | sed 's/.*current governing policy: //' | tr -d ' ')
                
                case "$governor_name" in
                    performance|perf) print_success "  CPU Governor: $governor_name (max performance)" ;;
                    powersave) print_warning "  CPU Governor: $governor_name (power-saving, may throttle CPU)" ;;
                    *) print_info "  CPU Governor: $governor_name" ;;
                esac
            fi
        fi
        
        echo ""
        
        # Show I/O scheduler
        if [[ -d /sys/block/sda/queue ]]; then
            local io_scheduler
            io_scheduler=$(cat /sys/block/sda/queue/scheduler 2>/dev/null | head -1 || true)
            
            echo "I/O Scheduler:"
            echo ""
            
            case "$io_scheduler" in
                *"mq-deadline"*) print_info "  Using $io_scheduler (good for latency-sensitive I/O)" ;;
                *"cfq"*|*"noop"*|"deadline") print_info "  Using $io_scheduler" ;;
                *) print_info "  Using $io_scheduler" ;;
            esac
        fi
        
    else
        echo "ℹ sysctl not available - skipping detailed kernel params"
    fi
    
    echo ""
}

kernel() {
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

    run_cluster_health_command kernel "$requested_nodes"
}

kernel-local() {
    kernel_local
}


uptime_local() {
    if [[ -f /proc/uptime ]]; then
        local uptime_seconds uptime_minutes uptime_hours uptime_days
        uptime_seconds=$(awk '{print $1}' /proc/uptime | cut -d. -f1)
        uptime_minutes=$((uptime_seconds / 60))
        uptime_hours=$((uptime_minutes / 60))
        uptime_days=$((uptime_hours / 24))
        
        local up_string=""
        if [[ "$uptime_days" -gt 0 ]]; then
            up_string+="${uptime_days}d "
        fi
        if [[ "$((uptime_hours % 24))" -gt 0 ]]; then
            up_string+="$(($uptime_hours % 24))h "
        fi
        if [[ "$((uptime_minutes % 60))" -gt 0 ]]; then
            up_string+="$(($uptime_minutes % 60))m "
        fi
        
        echo "System Uptime:"
        echo "--------------"
        echo ""
        echo "  $up_string$(command uptime | cut -d',' -f1 | cut -d' ' -f2-)"
        echo ""
    else
        print_error "Cannot read /proc/uptime"
        return 1
    fi
    
    # Show additional uptime info
    echo ""
    local current_time
    current_time=$(date '+%Y-%m-%d %H:%M:%S %Z')
    echo "Current Time: $current_time"
    
    if [[ -f /etc/os-release ]]; then
        local os_name os_version
        os_name=$(grep '^NAME=' /etc/os-release | cut -d'=' -f2 | tr -d '"' | xargs)
        os_version=$(grep '^VERSION=' /etc/os-release | cut -d'=' -f2 | tr -d '"' | xargs)
        
        echo "OS Info:      $os_name"
        if [[ -n "$os_version" ]]; then
            echo "              $os_version"
        fi
    else
        echo "OS Info:      unknown"
    fi
    
    echo ""
}

uptime() {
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

    run_cluster_health_command uptime "$requested_nodes"
}

uptime-local() {
    uptime_local
}

# Export all functions for sourcing by main script
export -f load_config print_header print_error print_success print_warning print_info usage get_online_nodes is_management_node parse_requested_nodes run_remote_health_command run_cluster_health_command cpu_local mem_local disk_local kernel_local uptime_local check_local check-local cpu cpu-local mem mem-local disk disk-local check status slurm kernel kernel-local uptime uptime-local
