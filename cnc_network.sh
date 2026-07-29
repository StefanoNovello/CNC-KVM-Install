#!/bin/bash
# =============================================================================
# Cisco CNC Network Configuration Driver
# Target OS : Rocky Linux (RHEL-compatible)
# Version   : 1.0
# Date      : 2026-07-10
# Purpose   : Generate a host-aware example network configuration or apply a
#             configuration by delegating to the existing CNC network scripts.
# =============================================================================

LOG_DIR="${VAR_LOG_DIR:-/var/log}"
LOG_FILE="${LOG_DIR}/cnc_network.log"
REPORT_FILE="${LOG_DIR}/cnc_network_report_$(date +%Y%m%d_%H%M%S).txt"

ERRORS=()
WARNINGS=()
RUN_START_EPOCH=$(date +%s)
RUN_END_LOGGED=false

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
NETWORK_SETUP_SCRIPT="${NETWORK_SETUP_SCRIPT_OVERRIDE:-${SCRIPT_DIR}/cnc_network_setup.sh}"

CONFIG_FILE=""
EXAMPLE_OUTPUT="./cnc_network.conf.example"

MODE=""
MGMT_INTF=""
MGMT_IP=""
MGMT_GW=""
MGMT_DNS=""
MGMT_DOMAIN=""
MGMT_VLAN=""
DATA_INTF=""
DATA_IP=""
DATA_GW=""
DATA_VLAN=""
BRIDGE_TOPOLOGY="auto"
DATA_INTF_ANY_STATE=false
NUM_VFS=2

BRIDGE_MGMT="intMgmt"
BRIDGE_DATA="intData"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

log() {
    local level="$1"
    local msg="$2"
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    mkdir -p "$LOG_DIR" 2>/dev/null || true
    echo "${ts} [${level}] ${msg}" >> "$LOG_FILE"
    case "$level" in
        INFO)    echo -e "  ${GREEN}[INFO]${NC}  ${msg}" ;;
        WARN)    echo -e "  ${YELLOW}[WARN]${NC}  ${msg}" ;;
        ERROR)   echo -e "  ${RED}[ERROR]${NC} ${msg}" ;;
        SECTION) echo -e "\n${CYAN}${BOLD}>>> ${msg}${NC}" ;;
        STEP)    echo -e "\n${BOLD}--- ${msg}${NC}" ;;
    esac
}

log_run_start() {
    log INFO "========== RUN START (pid=$$, cwd=$(pwd), args: $*) =========="
}

log_run_end() {
    local rc="$1"
    [ "$RUN_END_LOGGED" = true ] && return
    RUN_END_LOGGED=true
    local duration=$(( $(date +%s) - RUN_START_EPOCH ))
    if [ "$rc" -eq 0 ]; then
        log INFO "========== RUN END (status=success, rc=${rc}, duration=${duration}s) =========="
    else
        log INFO "========== RUN END (status=aborted, rc=${rc}, duration=${duration}s) =========="
    fi
}

on_exit() {
    local rc=$?
    log_run_end "$rc"
}

trap on_exit EXIT

record_error() {
    ERRORS+=("$1")
    log ERROR "$1"
}

record_warning() {
    WARNINGS+=("$1")
    log WARN "$1"
}

fatal() {
    record_error "FATAL: $1"
    exit 1
}

usage() {
    echo ""
    echo -e "${BOLD}Usage:${NC}"
    echo ""
    echo "  Generate a host-aware example configuration:"
    echo "    $0"
    echo ""
    echo "  Apply a configuration file:"
    echo "    sudo $0 /path/to/cnc_network.conf"
    echo "    sudo $0 --config /path/to/cnc_network.conf"
    echo ""
    echo "  Optional:"
    echo "    --write-example <path>  Write example config to this path"
    echo "    --help                  Show this help"
    echo ""
    exit 1
}

parse_args() {
    if [ "$#" -eq 0 ]; then
        return 0
    fi

    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            --config)
                CONFIG_FILE="$2"
                shift 2
                ;;
            --write-example)
                EXAMPLE_OUTPUT="$2"
                shift 2
                ;;
            --help|-h)
                usage
                ;;
            --*)
                echo -e "${RED}Unknown argument: $1${NC}"
                usage
                ;;
            *)
                if [ -n "$CONFIG_FILE" ]; then
                    echo -e "${RED}ERROR: Multiple config files provided${NC}"
                    usage
                fi
                CONFIG_FILE="$1"
                shift
                ;;
        esac
    done
}

get_default_interface() {
    ip route show default 2>/dev/null | awk '/default/ {print $5; exit}'
}

get_bridge_uplink_interface() {
    local bridge_name="$1"
    bridge link show 2>/dev/null | awk -v b="$bridge_name" '$0 ~ ("master " b) {gsub(":", "", $2); print $2; exit}'
}

get_interface_ipv4_cidr() {
    local intf="$1"
    [ -n "$intf" ] || return 0
    ip -o -4 addr show dev "$intf" scope global 2>/dev/null | awk '{print $4; exit}'
}

get_interface_default_gateway() {
    local intf="$1"
    [ -n "$intf" ] || return 0
    ip route show default dev "$intf" 2>/dev/null | awk '/default/ {print $3; exit}'
}

get_primary_dns() {
    awk '/^nameserver[[:space:]]+[0-9.]+/ {print $2; exit}' /etc/resolv.conf 2>/dev/null
}

get_search_domain() {
    awk '/^(search|domain)[[:space:]]+/ {print $2; exit}' /etc/resolv.conf 2>/dev/null
}

get_connected_physical_nics() {
    for p in /sys/class/net/*; do
        local intf
        intf=$(basename "$p")
        case "$intf" in
            lo|virbr*|vnet*|docker*|veth*|br-*|tun*|tap*|${BRIDGE_MGMT}|${BRIDGE_DATA}) continue ;;
        esac
        [ -d "/sys/class/net/${intf}/device" ] || continue
        [ -e "/sys/class/net/${intf}/device/physfn" ] && continue
        [ -f "/sys/class/net/${intf}/carrier" ] || continue
        [ "$(cat "/sys/class/net/${intf}/carrier" 2>/dev/null || echo 0)" = "1" ] || continue
        echo "$intf"
    done
}

detect_secondary_interface() {
    local exclude_intf="$1"
    get_connected_physical_nics | while IFS= read -r intf; do
        [ "$intf" = "$exclude_intf" ] && continue
        echo "$intf"
        break
    done
}

interface_supports_sriov_pf() {
    local intf="$1"
    [ -n "$intf" ] || return 1
    [ -d "/sys/class/net/${intf}/device" ] || return 1
    [ -e "/sys/class/net/${intf}/device/physfn" ] && return 1
    [ -f "/sys/class/net/${intf}/device/sriov_totalvfs" ] || return 1
    local totalvfs
    totalvfs=$(cat "/sys/class/net/${intf}/device/sriov_totalvfs" 2>/dev/null || echo 0)
    [ "$totalvfs" -gt 0 ]
}

detect_example_settings() {
    MGMT_INTF=$(get_default_interface)
    if [ "$MGMT_INTF" = "$BRIDGE_MGMT" ]; then
        local mgmt_uplink
        mgmt_uplink=$(get_bridge_uplink_interface "$BRIDGE_MGMT")
        [ -n "$mgmt_uplink" ] && MGMT_INTF="$mgmt_uplink"
    fi

    MGMT_IP=$(get_interface_ipv4_cidr "$MGMT_INTF")
    MGMT_GW=$(get_interface_default_gateway "$MGMT_INTF")
    MGMT_DNS=$(get_primary_dns)
    MGMT_DOMAIN=$(get_search_domain)
    DATA_INTF=$(detect_secondary_interface "$MGMT_INTF")
    [ -n "$DATA_INTF" ] && DATA_IP=$(get_interface_ipv4_cidr "$DATA_INTF")
    [ -n "$DATA_INTF" ] && DATA_GW=$(get_interface_default_gateway "$DATA_INTF")

    local mgmt_sriov=false
    local data_sriov=false
    interface_supports_sriov_pf "$MGMT_INTF" && mgmt_sriov=true
    interface_supports_sriov_pf "$DATA_INTF" && data_sriov=true

    if [ "$mgmt_sriov" = true ] && { [ -z "$DATA_INTF" ] || [ "$data_sriov" = true ]; }; then
        MODE="sriov"
        if [ -z "$DATA_INTF" ] || [ "$data_sriov" != true ]; then
            DATA_INTF=""
            DATA_IP=""
            DATA_GW=""
        fi
    else
        MODE="bridge"
        if [ -n "$DATA_INTF" ]; then
            BRIDGE_TOPOLOGY="dual"
        else
            BRIDGE_TOPOLOGY="single"
        fi
    fi
}

generate_example_config() {
    log SECTION "Generating Example Configuration"
    detect_example_settings

    local output_path="$EXAMPLE_OUTPUT"
    mkdir -p "$(dirname "$output_path")" 2>/dev/null || true

    cat > "$output_path" <<EOF
# Cisco CNC network configuration
# Generated on: $(date)
# Host: $(hostname -f 2>/dev/null || hostname)
#
# Edit this file, then apply it with:
#   sudo $0 $output_path
#
# Mode choices:
#   MODE="bridge"  -> delegates to cnc_network_setup.sh --force-bridge
#   MODE="sriov"   -> delegates to cnc_network_setup.sh and requires SR-IOV-capable PFs

MODE="${MODE}"

# Common settings
MGMT_INTF="${MGMT_INTF}"
MGMT_IP="${MGMT_IP}"
MGMT_GW="${MGMT_GW}"
MGMT_DNS="${MGMT_DNS}"
MGMT_DOMAIN="${MGMT_DOMAIN}"
DATA_INTF="${DATA_INTF}"
DATA_IP="${DATA_IP}"
DATA_GW="${DATA_GW}"

# Bridge settings
BRIDGE_TOPOLOGY="${BRIDGE_TOPOLOGY}"
DATA_INTF_ANY_STATE=false
# For single-NIC VLAN split bridge mode, change BRIDGE_TOPOLOGY to "vlan-split"
# and set DATA_VLAN to a VLAN ID such as 120.
DATA_VLAN=""

# SR-IOV settings
NUM_VFS=2
MGMT_VLAN=""

# Optional data VLAN for dual-interface SR-IOV or VLAN-split bridge mode
# Leave empty unless required by your design.
# DATA_VLAN="120"
EOF

    if [ "$MODE" = "sriov" ]; then
        cat >> "$output_path" <<EOF

# Auto-detected capability summary:
#   Preferred mode: SR-IOV
#   Management PF : ${MGMT_INTF}
#   Data PF       : ${DATA_INTF:-<single-interface SR-IOV>}
EOF
    else
        cat >> "$output_path" <<EOF

# Auto-detected capability summary:
#   Preferred mode : Bridge
#   Mgmt interface : ${MGMT_INTF}
#   Data interface : ${DATA_INTF:-<not detected>}
#   Topology       : ${BRIDGE_TOPOLOGY}
EOF
    fi

    log INFO "Example configuration written to ${output_path}"
    echo ""
    echo -e "  ${GREEN}[INFO]${NC}  Wrote example config: ${output_path}"
    echo -e "  ${CYAN}Next: edit the file, then run:${NC}"
    echo -e "  ${BOLD}sudo $0 ${output_path}${NC}"
}

load_config() {
    log SECTION "Loading Configuration"
    [ -f "$CONFIG_FILE" ] || fatal "Configuration file not found: ${CONFIG_FILE}"

    log INFO "Loading trusted shell config: ${CONFIG_FILE}"
    # shellcheck disable=SC1090
    source "$CONFIG_FILE"

    case "$MODE" in
        bridge|sriov) ;;
        *) fatal "MODE must be set to 'bridge' or 'sriov' in ${CONFIG_FILE}" ;;
    esac

    case "$BRIDGE_TOPOLOGY" in
        auto|single|vlan-split|dual) ;;
        *) fatal "BRIDGE_TOPOLOGY must be one of: auto, single, vlan-split, dual" ;;
    esac

    case "$DATA_INTF_ANY_STATE" in
        true|false) ;;
        *) fatal "DATA_INTF_ANY_STATE must be true or false" ;;
    esac

    [[ "$NUM_VFS" =~ ^[0-9]+$ ]] || fatal "NUM_VFS must be an integer"
    [ "$NUM_VFS" -ge 1 ] || fatal "NUM_VFS must be at least 1"

    [ -n "$MGMT_INTF" ] || fatal "MGMT_INTF must be set"
}

validate_scripts() {
    [ -x "$NETWORK_SETUP_SCRIPT" ] || [ -f "$NETWORK_SETUP_SCRIPT" ] || fatal "Required script not found: ${NETWORK_SETUP_SCRIPT}"
}

validate_sriov_config() {
    if [ "${CNC_NETWORK_SKIP_SRIOV_VALIDATION:-false}" = true ]; then
        log WARN "Skipping SR-IOV capability validation due to CNC_NETWORK_SKIP_SRIOV_VALIDATION=true"
        return 0
    fi

    interface_supports_sriov_pf "$MGMT_INTF" || fatal "Management interface ${MGMT_INTF} is not SR-IOV capable"
    if [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ]; then
        interface_supports_sriov_pf "$DATA_INTF" || fatal "Data interface ${DATA_INTF} is not SR-IOV capable"
    fi
}

build_network_setup_args() {
    NETWORK_SETUP_ARGS=()
    [ -n "$MGMT_INTF" ] && NETWORK_SETUP_ARGS+=(--mgmt-intf "$MGMT_INTF")
    [ -n "$MGMT_IP" ] && NETWORK_SETUP_ARGS+=(--mgmt-ip "$MGMT_IP")
    [ -n "$MGMT_GW" ] && NETWORK_SETUP_ARGS+=(--mgmt-gw "$MGMT_GW")
    [ -n "$MGMT_DNS" ] && NETWORK_SETUP_ARGS+=(--mgmt-dns "$MGMT_DNS")
    [ -n "$MGMT_DOMAIN" ] && NETWORK_SETUP_ARGS+=(--mgmt-domain "$MGMT_DOMAIN")
    [ -n "$MGMT_VLAN" ] && NETWORK_SETUP_ARGS+=(--mgmt-vlan "$MGMT_VLAN")

    if [ -n "$DATA_INTF" ]; then
        if [ "$DATA_INTF_ANY_STATE" = true ]; then
            NETWORK_SETUP_ARGS+=(--data-intf-any-state "$DATA_INTF")
        else
            NETWORK_SETUP_ARGS+=(--data-intf "$DATA_INTF")
        fi
    fi

    [ -n "$DATA_IP" ] && NETWORK_SETUP_ARGS+=(--data-ip "$DATA_IP")
    [ -n "$DATA_GW" ] && NETWORK_SETUP_ARGS+=(--data-gw "$DATA_GW")
    [ -n "$DATA_VLAN" ] && NETWORK_SETUP_ARGS+=(--data-vlan "$DATA_VLAN")
    [ -n "$BRIDGE_TOPOLOGY" ] && NETWORK_SETUP_ARGS+=(--bridge-topology "$BRIDGE_TOPOLOGY")
    [ -n "$NUM_VFS" ] && NETWORK_SETUP_ARGS+=(--num-vfs "$NUM_VFS")
}

dispatch_from_config() {
    log SECTION "Applying Configuration"
    validate_scripts
    build_network_setup_args

    local printable_cmd
    if [ "$MODE" = "bridge" ]; then
        printf -v printable_cmd '%q ' "$NETWORK_SETUP_SCRIPT" --force-bridge "${NETWORK_SETUP_ARGS[@]}"
        log INFO "Dispatching bridge setup via cnc_network_setup.sh"
        echo -e "  ${CYAN}Executing:${NC} ${BOLD}${printable_cmd}${NC}"
        exec "$NETWORK_SETUP_SCRIPT" --force-bridge "${NETWORK_SETUP_ARGS[@]}"
    fi

    validate_sriov_config
    printf -v printable_cmd '%q ' "$NETWORK_SETUP_SCRIPT" "${NETWORK_SETUP_ARGS[@]}"
    log INFO "Dispatching SR-IOV setup via cnc_network_setup.sh"
    echo -e "  ${CYAN}Executing:${NC} ${BOLD}${printable_cmd}${NC}"
    exec "$NETWORK_SETUP_SCRIPT" "${NETWORK_SETUP_ARGS[@]}"
}

log_run_start "$@"
parse_args "$@"

if [ -z "$CONFIG_FILE" ]; then
    generate_example_config
    exit 0
fi

load_config
dispatch_from_config
