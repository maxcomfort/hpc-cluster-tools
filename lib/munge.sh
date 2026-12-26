#!/bin/bash
# HPC Cluster Munge Key Management Functions
set -euo pipefail

HPC_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_BASE_DIR="$(cd "$HPC_LIB_DIR/.." && pwd)"
CONFIG_FILE="${HPC_CLUSTER_TOOLS_CONFIG:-$SCRIPT_BASE_DIR/config/hpcclustertools.conf}"
MUNGE_KEY_FILE="${HPC_MUNGE_KEY_FILE:-/etc/munge/mungekey}"
MUNGE_CONF_FILE="${HPC_MUNGE_CONF_FILE:-/etc/munge/munge.conf}"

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
    echo "  Munge Key & Service Management"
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
    echo "  setup [nodes...]        - Setup Munge on head and selected/all nodes"
    echo "  restart                 - Restart munged service"
    echo "  check [nodes...]        - Check Munge on head and selected/all nodes"
    echo ""
    exit "$@"
}

ensure_munge_config_local() {
    local munge_conf="$MUNGE_CONF_FILE"

    if [[ -f "$munge_conf" ]]; then
        return 0
    fi

    mkdir -p "$(dirname "$munge_conf")"
    cat > "$munge_conf" << EOF
# Munge configuration file
# This is a simple configuration for HPC clusters

# Do not listen on this port (0 = use default)
PORT=3632

# Enable logging to syslog (default)
LOG=/var/log/munged

# Set the key source to the mungekey file
KEYFILE=$MUNGE_KEY_FILE

# For distributed clusters, specify the hostname that manages keys
# KEYHOST=your-master-node-hostname
EOF

    sed -i.bak '/^DEBUG/d' "$munge_conf" 2>/dev/null || true
    rm -f "${munge_conf}.bak" 2>/dev/null || true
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

get_online_nodes() {
    if ! type -P sinfo >/dev/null 2>&1; then
        print_error "sinfo not found. SLURM is required to discover compute nodes."
        return 1
    fi

    local nodes
    if ! nodes=$(command sinfo --noheader --Node \
        --states=idle,alloc,mix,comp,drain --format=%N 2>/dev/null); then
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

setup_local() {
    echo "Setting up Munge keys..."
    echo "------------------------"
    echo ""
    
    if ! command -v mungekey &>/dev/null && ! command -v munge_keygen &>/dev/null; then
        print_warning "Munge key generator not found. Please install munge package."
        print_info "sudo apt-get install munge (Debian/Ubuntu)"
        print_info "sudo yum install munge (CentOS/RHEL)"
        return 1
    fi
    
    local munge_conf="$MUNGE_CONF_FILE"
    local munge_key="$MUNGE_KEY_FILE"
    
    echo "Current Status:"
    echo "---------------"
    echo ""
    
    # Check if mungekey exists
    if [[ -f "$munge_key" ]]; then
        print_info "Munge key already exists: $munge_key"
        
        local munge_owner munge_group
        munge_owner=$(stat -c '%U' "$munge_key" 2>/dev/null || echo "unknown")
        munge_group=$(stat -c '%G' "$munge_key" 2>/dev/null || echo "unknown")
        
        print_info "  Owner: $munge_owner, Group: $munge_group"
        print_info "  Permissions: $(stat -c '%a' "$munge_key" 2>/dev/null || echo 'unknown')"
    else
        print_warning "Munge key not found."
    fi
    
    echo ""
    read -p "Generate new munge key? [n/y]: " generate_new
    
    if [[ -z "$generate_new" ]] || [[ "$generate_new" == "n" ]]; then
        print_info "Skipping key generation."
        return 0
    elif [[ "$generate_new" != "y" && "$generate_new" != "Y" ]]; then
        print_error "Invalid input. Please enter 'y' or press Enter to skip."
        return 1
    fi
    
    # Generate new munge key (this will fail if already exists, which is expected)
    echo ""
    print_info "Generating new munge key..."
    
    # Attempt to generate the key (will create it fresh)
    rm -f "$munge_key" 2>/dev/null || true
    
    if command -v mungekey &>/dev/null; then
        if ! mungekey --keyfile "$munge_key"; then
            print_error "Failed to generate munge key."
            return 1
        fi
    elif ! munge_keygen "$munge_key"; then
        print_error "Failed to generate munge key."
        return 1
    fi
    
    # Set proper permissions on munge key file (mode 400, owner read only)
    chmod 400 "$munge_key"
    
    local munge_user
    munge_user=$(getent passwd munge | cut -d: -f1) || munge_user="n/a"
    
    if [[ "$munge_user" != "n/a" ]]; then
        # Ensure proper ownership
        chown root:$munge_user "$munge_key"
        chmod 400 "$munge_key"
        
        print_success "Munge key generated successfully!"
        echo ""
        print_info "  Key location: $munge_key"
        print_info "  Ownership: $(stat -c '%U:%G' "$munge_key")"
        print_info "  Permissions: $(stat -c '%a' "$munge_key")"
    else
        # Just set permissions if user doesn't exist yet
        chmod 400 "$munge_key"
        
        print_success "Munge key generated successfully!"
        echo ""
        print_info "  Key location: $munge_key"
        print_info "  Permissions: $(stat -c '%a' "$munge_key")"
    fi

    # Configure munge.conf if it doesn't exist
    if [[ ! -f "$munge_conf" ]]; then
        echo ""
        print_info "Creating $munge_conf..."
        ensure_munge_config_local
        print_success "Configuration created."
    fi

    return 0
}

setup_config_local() {
    ensure_munge_config_local
}

setup-config-local() {
    setup_config_local
}

copy_munge_key_to_node() {
    local node="${1:-}"
    local key_file="${2:-$MUNGE_KEY_FILE}"

    if [[ -z "$node" ]]; then
        print_error "A compute node is required."
        return 1
    fi

    local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
    local remote_command
    remote_command="sudo -n tee /etc/munge/mungekey >/dev/null &&
        sudo -n chmod 400 /etc/munge/mungekey &&
        sudo -n chown root:munge /etc/munge/mungekey &&
        sudo -n /usr/bin/clstools munge setup-config-local"

    command cat "$key_file" |
        command ssh -o BatchMode=yes -o ConnectTimeout=10 \
            "${admin_user}@${node}" "$remote_command"
}

setup() {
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

    if ! setup_local; then
        exit 1
    fi

    ensure_munge_config_local

    if [[ ! -f "$MUNGE_KEY_FILE" ]]; then
        print_error "Munge key was not generated: $MUNGE_KEY_FILE"
        exit 1
    fi

    if ! chmod 400 "$MUNGE_KEY_FILE"; then
        print_error "Failed to set Munge key permissions: $MUNGE_KEY_FILE"
        exit 1
    fi

    local munge_user
    munge_user=$(getent passwd munge | cut -d: -f1) || munge_user="n/a"
    if [[ "$munge_user" != "n/a" ]]; then
        if ! chown "root:$munge_user" "$MUNGE_KEY_FILE"; then
            print_error "Failed to set Munge key ownership: $MUNGE_KEY_FILE"
            exit 1
        fi
    fi

    local nodes
    if [[ -n "$requested_nodes" ]]; then
        nodes="$requested_nodes"
    else
        if ! nodes=$(get_online_nodes); then
            exit 1
        fi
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
        print_warning "No compute nodes selected for Munge setup."
        exit 0
    fi

    local failures=0
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        print_info "Installing Munge key on $node..."
        if copy_munge_key_to_node "$node" "$MUNGE_KEY_FILE"; then
            print_success "Munge key and configuration installed on $node"
        else
            print_error "Failed to install Munge on $node"
            failures=$((failures + 1))
        fi
    done <<< "$compute_nodes"

    if [[ "$failures" -gt 0 ]]; then
        print_error "$failures compute node Munge setup(s) failed"
        exit 1
    fi

    print_success "Munge setup completed on the head and selected compute nodes"
    exit 0
}


restart_local() {
    if ! command -v systemctl &>/dev/null; then
        print_warning "systemctl not found. Are you using systemd?"
        echo ""
        print_info "Alternative methods to start munged:"
        echo "  # For SysV init:"
        echo "  service munge restart"
        exit 1
    fi
    
    local status_output
    status_output=$(systemctl status munge.service 2>&1 || true)
    
    if [[ "$status_output" == *"not found"* ]] || [[ "$status_output" == *"Unknown unit"* ]]; then
        print_warning "munge.service not found."
        
        if command -v service &>/dev/null; then
            echo ""
            print_info "Trying SysV init style restart..."
            service munge restart 2>&1 || {
                print_error "Failed to restart munge service."
                exit 1
            }
        else
            print_error "No init system found."
            exit 1
        fi
        
    else
        # Service exists, check if it's running
        if [[ "$status_output" == *"active (running)"* ]]; then
            echo "Restarting munge service..."
            systemctl restart munge.service
            
            print_success "Munge service restarted successfully."
        else
            print_warning "Munge service is not currently active."
            
            read -p "Start the munge service? [y/n]: " start_confirm
            if [[ -z "$start_confirm" ]] || [[ "$start_confirm" == "n" ]]; then
                exit 0
            elif [[ "$start_confirm" != "y" && "$start_confirm" != "Y" ]]; then
                print_error "Invalid input."
                exit 1
            fi
            
            systemctl start munge.service

            if systemctl is-active --quiet munge.service; then
                print_success "Munge service started successfully."
            else
                print_error "Failed to start munge service."
                exit 1
            fi
        fi
    fi
    
    # Enable service on boot if possible
    if echo "$status_output" | grep -q "active (running)" || echo "$status_output" | grep -q "PID:.*[0-9]"; then
        local enable_status
        enable_status=$(systemctl is-enabled munge.service 2>&1 || true)
        
        if [[ "$enable_status" != "enabled" ]]; then
            print_info "Enabling munge service on boot..."
            systemctl enable munge.service || {
                print_warning "Could not enable munge service on boot."
            }
        fi
    fi
    
    echo ""
    # Verify configuration
    check-local 2>/dev/null || true
}

restart() {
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
    local overall_status="HEALTHY"

    if [[ -z "$nodes" ]]; then
        local local_hostname
        local_hostname=$(hostname)

        echo "Head Node Munge Restart: $local_hostname"
        echo "--------------------------------"
        echo ""
        if (restart_local); then
            print_success "Head node Munge restart passed"
        else
            print_error "Head node Munge restart failed"
            overall_status="CRITICAL"
        fi

        echo ""

        if ! nodes=$(get_online_nodes); then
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

        nodes="$compute_nodes"
    fi

    local failures=0
    local node
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if is_management_node "$node"; then
            echo "Head Node Munge Restart: $node"
            echo "--------------------------------"
            echo ""
            if (restart_local); then
                print_success "Head node Munge restart passed"
            else
                print_error "Head node Munge restart failed"
                failures=$((failures + 1))
                overall_status="CRITICAL"
            fi
        else
            local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
            echo "Compute Node Munge Restart: $node"
            echo "--------------------------------"
            echo ""
            if command ssh -o BatchMode=yes -o ConnectTimeout=10 \
                "${admin_user}@${node}" \
                "sudo -n /usr/bin/clstools munge restart-local"; then
                print_success "Compute node $node Munge restart passed"
            else
                print_error "Compute node $node Munge restart failed"
                failures=$((failures + 1))
                overall_status="CRITICAL"
            fi
        fi

        echo ""
    done <<< "$nodes"

    if [[ "$failures" -gt 0 ]]; then
        print_error "$failures node Munge restart(s) failed"
    fi

    echo "Cluster Munge Restart Summary: $overall_status"
    if [[ "$overall_status" != "HEALTHY" ]]; then
        exit 1
    fi

    exit 0
}

restart-local() {
    print_header
    restart_local
}


check_local() {
    local exit_code=0
    local check_count=0
    local pass_count=0
    
    echo "Munge Configuration Check:"
    echo "--------------------------"
    echo ""
    
    # Check 1: Munge key generator command exists
    ((check_count++))
    if command -v munge_keygen &>/dev/null || command -v mungekey &>/dev/null; then
        print_success "✓ Munge key generator is available"
        ((pass_count++))
    else
        print_error "✗ Munge key generator not found (install munge package)"
        exit_code=1
    fi
    
    echo ""
    
    # Check 2: munge key file exists
    local munge_key="$MUNGE_KEY_FILE"
    ((check_count++))
    if [[ -f "$munge_key" ]]; then
        print_success "✓ Munge key exists: $munge_key"
        ((pass_count++))
        
        # Verify permissions
        local perms
        perms=$(stat -c '%a' "$munge_key" 2>/dev/null || echo "unknown")
        
        if [[ "$perms" == "400" ]]; then
            ((check_count++))
            print_success "  Key has correct permissions (400)"
            ((pass_count++))
        else
            ((check_count++))
            print_warning "  Key permissions are $perms (expected 400)"
            echo ""
            print_info "  Fix with: sudo chmod 400 $munge_key"
        fi
        
    else
        print_error "✗ Munge key not found at $munge_key"
        exit_code=1
    fi
    
    echo ""
    
    # Check 3: munge.conf exists and has correct settings
    local munge_conf="$MUNGE_CONF_FILE"
    ((check_count++))
    if [[ -f "$munge_conf" ]]; then
        print_success "✓ Munge configuration exists: $munge_conf"
        ((pass_count++))
        
        # Verify KEYFILE is set correctly
        if grep -q "^KEYFILE=$munge_key$" "$munge_conf" 2>/dev/null || \
           grep -q "KEYFILE\s*=.*$munge_key" "$munge_conf" 2>/dev/null; then
            ((check_count++))
            print_success "  KEYFILE is set correctly"
            ((pass_count++))
        else
            ((check_count++))
            print_warning "  KEYFILE may not be set correctly (manual check recommended)"
            echo ""
            print_info "  Expected: KEYFILE=/etc/munge/mungekey"
        fi
        
    else
        print_error "✗ Munge configuration not found at $munge_conf"
        exit_code=1
        
        echo ""
        print_info "Create munge.conf with:"
        print_info "  PORT=3632"
        print_info "  LOG=/var/log/munged"
        print_info "  KEYFILE=/etc/munge/mungekey"
    fi
    
    echo ""
    
    # Check 4: munged service status (if applicable)
    ((check_count++))
    if command -v systemctl &>/dev/null; then
        local status_output
        status_output=$(systemctl status munge.service 2>&1 || true)
        
        if [[ "$status_output" == *"not found"* ]] || [[ "$status_output" == *"Unknown unit"* ]]; then
            print_warning "✗ munge.service not found in systemd"
            exit_code=1
        else
            local active_status
            active_status=$(echo "$status_output" | grep -E "(active|running)" | head -1 || true)
            
            if [[ -n "$active_status" ]]; then
                print_success "✓ munge.service is ${active_status:0:3}()"
                ((pass_count++))
            else
                print_warning "⚠ munge.service status unclear"
            fi
        fi
    elif command -v service &>/dev/null; then
        local status_output
        status_output=$(service munge status 2>&1 || true)
        
        if [[ "$status_output" == *"stopped"* ]] && echo "$status_output" | grep -q "main process"; then
            print_warning "⚠ Munged appears to be stopped"
        else
            print_success "✓ Munged service is running (SysV init)"
            ((pass_count++))
        fi
    fi
    
    echo ""
    echo "Summary: $pass_count/$check_count checks passed"
    
    if [[ $exit_code -eq 0 ]]; then
        print_success "All checks passed!"
        return 0
    else
        print_error "Configuration issues found. See warnings above."
        return "$exit_code"
    fi
}

check-local() {
    check_local
}

check() {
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
    local overall_status="HEALTHY"

    if [[ -z "$nodes" ]]; then
        local local_hostname
        local_hostname=$(hostname)

        echo "Head Node Munge Status: $local_hostname"
        echo "--------------------------------"
        echo ""
        if check_local; then
            print_success "Head node Munge check passed"
        else
            print_error "Head node Munge check failed"
            overall_status="CRITICAL"
        fi

        echo ""

        if ! nodes=$(get_online_nodes); then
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

        nodes="$compute_nodes"
    fi

    local failures=0
    local node
    while IFS= read -r node; do
        [[ -n "$node" ]] || continue

        if is_management_node "$node"; then
            echo "Head Node Munge Status: $node"
            echo "--------------------------------"
            echo ""
            if check_local; then
                print_success "Head node Munge check passed"
            else
                print_error "Head node Munge check failed"
                failures=$((failures + 1))
                overall_status="CRITICAL"
            fi
        else
            local admin_user="${HPC_ADMIN_USER:-${SUDO_USER:-$(id -un)}}"
            echo "Compute Node Munge Status: $node"
            echo "--------------------------------"
            echo ""
            if command ssh -o BatchMode=yes -o ConnectTimeout=10 \
                "${admin_user}@${node}" "clstools munge check-local"; then
                print_success "Compute node $node Munge check passed"
            else
                print_error "Compute node $node Munge check failed"
                failures=$((failures + 1))
                overall_status="CRITICAL"
            fi
        fi

        echo ""
    done <<< "$nodes"

    if [[ "$failures" -gt 0 ]]; then
        print_error "$failures node Munge check(s) failed"
    fi

    echo "Cluster Munge Summary: $overall_status"
    if [[ "$overall_status" != "HEALTHY" ]]; then
        exit 1
    fi

    exit 0
}

# Export all functions for sourcing by main script
export -f load_config print_header print_error print_success print_warning print_info usage parse_requested_nodes get_online_nodes is_management_node ensure_munge_config_local setup_local setup_config_local setup-config-local copy_munge_key_to_node setup restart_local restart-local restart check_local check-local check
