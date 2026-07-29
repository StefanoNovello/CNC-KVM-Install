#!/bin/bash
# =============================================================================
# Cisco CNC Network Setup Script
# Target OS : Rocky Linux (RHEL-compatible)
# Version   : 3.0
# Date      : 2026-06-25
# Changes   : - tmux check and guidance added (screen removed)
#             - SSH interface detection and disconnection warning
#             - Auto SRIOV detection with bridge fallback
#             - --force-bridge flag
# =============================================================================
#
# Usage:
#   sudo ./cnc_network_setup.sh \
#       --mgmt-intf eth0 --mgmt-ip 192.168.1.10/24 \
#       --mgmt-gw 192.168.1.1 --mgmt-dns 192.168.1.53 \
#       --data-intf eth1 --data-ip 10.0.0.10/24 \
#       --data-gw 10.0.0.1
#
#   Add --force-bridge to skip SRIOV detection and use bridge mode.
#
# =============================================================================

# --- Log files ---------------------------------------------------------------
LOG_FILE="/var/log/cnc_network.log"
REPORT_FILE="/var/log/cnc_network_report_$(date +%Y%m%d_%H%M%S).txt"

# --- Runtime state -----------------------------------------------------------
ERRORS=()
WARNINGS=()
MODE=""
FORCE_BRIDGE=false
REBOOT_REQUIRED=false
RUN_START_EPOCH=$(date +%s)
RUN_END_LOGGED=false

# Management params
MGMT_INTF=""
MGMT_IP=""
MGMT_GW=""
MGMT_DNS=""
MGMT_DOMAIN=""
MGMT_METRIC=50
MGMT_VLAN=""

# Data params
DATA_INTF=""
DATA_IP=""
DATA_GW=""
DATA_METRIC=90
DATA_VLAN=""
DATA_BRIDGE_CONFIGURED=false
DATA_INTF_ALLOW_DOWN=false
BRIDGE_TOPOLOGY="auto"

# SRIOV
NUM_VFS=2

# Bridge names
BRIDGE_MGMT="intMgmt"
BRIDGE_DATA="intData"

# SSH session info (populated by detect_ssh_interface)
SSH_LOCAL_IP=""
SSH_INTF=""

# --- Colour codes ------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# =============================================================================
# HELPER FUNCTIONS
# =============================================================================

log() {
    local level="$1"
    local msg="$2"
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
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

check_rc() {
    local rc=$1
    local ok_msg="$2"
    local fail_msg="$3"
    if [ "$rc" -eq 0 ]; then
        log INFO "PASS – ${ok_msg}"
        return 0
    else
        record_error "FAIL – ${fail_msg}"
        return 1
    fi
}

banner() {
    local line="============================================================"
    echo -e "\n${BOLD}${line}${NC}"
    echo -e "${BOLD}  $1${NC}"
    echo -e "${BOLD}${line}${NC}"
    echo "" >> "$LOG_FILE"
    echo "$line" >> "$LOG_FILE"
    echo "  $1" >> "$LOG_FILE"
    echo "$line" >> "$LOG_FILE"
}

ask_yes_no() {
    local prompt="$1"
    while true; do
        read -rp "$(echo -e "${YELLOW}  [PROMPT]${NC} ${prompt} [y/n]: ")" yn
        case "$yn" in
            [Yy]*) return 0 ;;
            [Nn]*) return 1 ;;
            *) echo "  Please answer y or n." ;;
        esac
    done
}

# =============================================================================
# ARGUMENT PARSING
# =============================================================================

usage() {
    echo ""
    echo -e "${BOLD}Usage:${NC}"
    echo ""
    echo "  Auto mode (tries SRIOV, falls back to bridge if not supported):"
    echo "    sudo $0 \\"
    echo "        --mgmt-intf <iface> --mgmt-ip <ip/mask> \\"
    echo "        --mgmt-gw <gw>      --mgmt-dns <dns> \\"
    echo "        --data-intf <iface> --data-ip <ip/mask> \\"
    echo "        --data-gw <gw>"
    echo ""
    echo "  Force bridge mode:"
    echo "    sudo $0 --force-bridge [same args as above]"
    echo ""
    echo "  Optional:"
    echo "    --num-vfs <n>          VFs per interface in SRIOV mode (default: 2)"
    echo "    --mgmt-vlan <id>       VLAN ID for management VF"
    echo "    --data-vlan <id>       VLAN ID for data VF"
    echo "    --bridge-topology <m>  Bridge layout: auto|single|vlan-split|dual"
    echo "                           single: management bridge only"
    echo "                           vlan-split: single NIC split by --data-vlan"
    echo "                           dual: separate data bridge using --data-intf"
    echo "    --data-intf-any-state <iface> Use this data interface even if link is down"
    echo "    --mgmt-domain <domain> DNS search domain (optional; default: none)"
    echo ""
    exit 1
}

parse_args() {
    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            --force-bridge) FORCE_BRIDGE=true;   shift ;;
            --mgmt-intf)    MGMT_INTF="$2";      shift 2 ;;
            --mgmt-ip)      MGMT_IP="$2";        shift 2 ;;
            --mgmt-gw)      MGMT_GW="$2";        shift 2 ;;
            --mgmt-dns)     MGMT_DNS="$2";       shift 2 ;;
            --mgmt-domain)  MGMT_DOMAIN="$2";    shift 2 ;;
            --mgmt-vlan)    MGMT_VLAN="$2";      shift 2 ;;
            --data-intf)    DATA_INTF="$2";      shift 2 ;;
            --data-intf-any-state) DATA_INTF="$2"; DATA_INTF_ALLOW_DOWN=true; shift 2 ;;
            --data-ip)      DATA_IP="$2";        shift 2 ;;
            --data-gw)      DATA_GW="$2";        shift 2 ;;
            --data-vlan)    DATA_VLAN="$2";      shift 2 ;;
            --bridge-topology) BRIDGE_TOPOLOGY="$2"; shift 2 ;;
            --num-vfs)      NUM_VFS="$2";        shift 2 ;;
            --help|-h)      usage ;;
            *) echo -e "${RED}Unknown argument: $1${NC}"; usage ;;
        esac
    done

    case "$BRIDGE_TOPOLOGY" in
        auto|single|vlan-split|dual) ;;
        *)
            echo -e "${RED}ERROR: --bridge-topology must be one of: auto, single, vlan-split, dual${NC}"
            usage
            ;;
    esac
}

get_default_interface() {
    ip route show default 2>/dev/null | awk '/default/ {print $5; exit}'
}

get_bridge_uplink_interface() {
    local bridge_name="$1"
    bridge link show 2>/dev/null \
        | awk -v b="$bridge_name" '$0 ~ ("master " b) {gsub(":", "", $2); print $2; exit}'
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
            lo|virbr*|vnet*|docker*|veth*|br-*|tun*|tap*) continue ;;
        esac
        [ -d "/sys/class/net/${intf}/device" ] || continue
        [ -f "/sys/class/net/${intf}/carrier" ] || continue
        local carrier
        carrier=$(cat "/sys/class/net/${intf}/carrier" 2>/dev/null || echo 0)
        [ "$carrier" = "1" ] || continue
        echo "$intf"
    done
}

valid_vlan_id() {
    local v="$1"
    [[ "$v" =~ ^[0-9]+$ ]] && [ "$v" -ge 1 ] && [ "$v" -le 4094 ]
}

detect_secondary_interface() {
    local exclude_intf="$1"
    ip -o link show up 2>/dev/null \
        | awk -F': ' '{print $2}' \
        | sed 's/@.*//' \
        | while IFS= read -r intf; do
            case "$intf" in
                ""|lo|"$exclude_intf"|virbr*|vnet*|docker*|veth*|br-*|tun*|tap*) continue ;;
            esac
            [ -d "/sys/class/net/${intf}/device" ] || continue
            [ -f "/sys/class/net/${intf}/carrier" ] || continue
            [ "$(cat "/sys/class/net/${intf}/carrier" 2>/dev/null || echo 0)" = "1" ] || continue
            echo "$intf"
            break
        done
}

autofill_network_settings() {
    log SECTION "Auto-Detecting Current Network Settings"

    [ -z "$MGMT_INTF" ] && MGMT_INTF=$(get_default_interface)
    [ -z "$MGMT_GW" ]   && MGMT_GW=$(get_interface_default_gateway "$MGMT_INTF")
    [ -z "$MGMT_IP" ]   && MGMT_IP=$(get_interface_ipv4_cidr "$MGMT_INTF")
    [ -z "$MGMT_DNS" ]  && MGMT_DNS=$(get_primary_dns)
    [ -z "$MGMT_DOMAIN" ] && MGMT_DOMAIN=$(get_search_domain)

    # Re-run safety/idempotency: when host is already bridged, default route may be
    # on the bridge itself (e.g. intMgmt). Use the physical uplink as MGMT_INTF to
    # avoid trying to enslave a bridge into itself on subsequent runs.
    if [ "$MGMT_INTF" = "$BRIDGE_MGMT" ]; then
        local mgmt_uplink
        mgmt_uplink=$(get_bridge_uplink_interface "$BRIDGE_MGMT")
        if [ -n "$mgmt_uplink" ]; then
            log INFO "Default route is on ${BRIDGE_MGMT}; using uplink ${mgmt_uplink} as management interface"
            MGMT_INTF="$mgmt_uplink"
        fi
    fi

    if [ -z "$DATA_INTF" ] && [ "$BRIDGE_TOPOLOGY" != "single" ] && [ "$BRIDGE_TOPOLOGY" != "vlan-split" ]; then
        DATA_INTF=$(detect_secondary_interface "$MGMT_INTF")
    fi

    if [ -n "$DATA_INTF" ] && [ "$DATA_INTF_ALLOW_DOWN" = true ]; then
        log INFO "Data interface explicitly set (any state allowed): ${DATA_INTF}"
    fi

    case "$BRIDGE_TOPOLOGY" in
        single)
            [ -n "$DATA_VLAN" ] && record_warning "Ignoring --data-vlan in single topology"
            [ -n "$DATA_INTF" ] && record_warning "Ignoring data interface in single topology"
            DATA_VLAN=""
            DATA_INTF=""
            ;;
        vlan-split)
            if [ -z "$DATA_VLAN" ]; then
                echo -e "${RED}ERROR: --bridge-topology vlan-split requires --data-vlan <1-4094>.${NC}"
                exit 1
            fi
            valid_vlan_id "$DATA_VLAN" || {
                echo -e "${RED}ERROR: --data-vlan must be an integer between 1 and 4094.${NC}"
                exit 1
            }
            [ -n "$DATA_INTF" ] && record_warning "Ignoring data interface in vlan-split topology"
            DATA_INTF=""
            ;;
        dual)
            if [ -z "$DATA_INTF" ]; then
                echo -e "${RED}ERROR: --bridge-topology dual requires --data-intf or --data-intf-any-state.${NC}"
                exit 1
            fi
            ;;
    esac

    # Single-connected-NIC policy:
    # - no --data-vlan => keep only management bridge in bridge mode
    # - with --data-vlan => build vlan-split data bridge from mgmt uplink
    local connected_nics
    connected_nics=$(get_connected_physical_nics | tr '\n' ' ')
    local connected_count
    connected_count=$(echo "$connected_nics" | awk '{print NF}')
    if [ "$BRIDGE_TOPOLOGY" = "auto" ] && [ "$connected_count" -eq 1 ]; then
        if [ -z "$DATA_INTF" ]; then
            if [ -n "$DATA_VLAN" ]; then
                valid_vlan_id "$DATA_VLAN" || {
                    echo -e "${RED}ERROR: --data-vlan must be an integer between 1 and 4094.${NC}"
                    exit 1
                }
                log INFO "Single connected NIC detected (${MGMT_INTF}). VLAN split requested: data VLAN ${DATA_VLAN}."
            else
                log INFO "Single connected NIC detected (${MGMT_INTF}). Bridge mode will use single bridge only (management)."
            fi
        fi
    fi

    if [ -n "$DATA_INTF" ]; then
        [ -z "$DATA_IP" ] && DATA_IP=$(get_interface_ipv4_cidr "$DATA_INTF")
        [ -z "$DATA_GW" ] && DATA_GW=$(get_interface_default_gateway "$DATA_INTF")
    fi

    if [ -z "$MGMT_INTF" ]; then
        echo -e "${RED}ERROR: Unable to auto-detect management interface. Provide --mgmt-intf.${NC}"
        exit 1
    fi

    log INFO "Detected/Effective mgmt interface : ${MGMT_INTF}"
    log INFO "Declared bridge topology         : ${BRIDGE_TOPOLOGY}"
    [ -n "$MGMT_IP" ] && log INFO "Detected/Effective mgmt IP        : ${MGMT_IP}" || log WARN "Management IP not detected"
    [ -n "$MGMT_GW" ] && log INFO "Detected/Effective mgmt gateway   : ${MGMT_GW}" || log WARN "Management gateway not detected"
    [ -n "$MGMT_DNS" ] && log INFO "Detected/Effective mgmt DNS       : ${MGMT_DNS}"
    [ -n "$MGMT_DOMAIN" ] && log INFO "Detected/Effective mgmt domain    : ${MGMT_DOMAIN}"

    if [ -n "$DATA_INTF" ]; then
        log INFO "Detected/Effective data interface : ${DATA_INTF}"
        [ -n "$DATA_IP" ] && log INFO "Detected/Effective data IP        : ${DATA_IP}" || log WARN "Data IP not detected"
        [ -n "$DATA_GW" ] && log INFO "Detected/Effective data gateway   : ${DATA_GW}"
    else
        record_warning "No secondary interface detected – running in single-interface mode"
    fi
}

# =============================================================================
# TMUX CHECK
# Must be the very first gate — before any network changes are made
# =============================================================================

check_tmux() {
    log SECTION "Session Safety Check – tmux"

    # --- Is tmux installed? --------------------------------------------------
    if ! command -v tmux &>/dev/null; then
        echo ""
        echo -e "${RED}${BOLD}  !! tmux is not installed !!${NC}"
        echo ""
        echo -e "  This script reconfigures the network interfaces on this host."
        echo -e "  If you are connected via SSH, your session WILL drop when the"
        echo -e "  management interface is taken down and rebuilt as a bridge."
        echo ""
        echo -e "  Without tmux the script will keep running on the server but"
        echo -e "  you will have no way to see its output or know if it succeeded"
        echo -e "  when you reconnect."
        echo ""
        echo -e "${YELLOW}  Install tmux first, then re-run this script inside a tmux session:${NC}"
        echo ""
        echo -e "    ${CYAN}sudo dnf install -y tmux${NC}"
        echo -e "    ${CYAN}tmux new -s cnc-setup${NC}"
        echo -e "    ${CYAN}sudo ./cnc_network_setup.sh [your arguments]${NC}"
        echo ""
        log ERROR "tmux not installed – aborting for safety."
        exit 1
    fi

    local tmux_ver
    tmux_ver=$(tmux -V 2>/dev/null || echo "unknown")
    log INFO "tmux is installed: ${tmux_ver}"

    # --- Are we already inside a tmux session? -------------------------------
    if [ -n "$TMUX" ]; then
        log INFO "PASS – Running inside a tmux session"
        echo -e "  ${GREEN}[INFO]${NC}  Running inside tmux – session is protected"
        return
    fi

    # --- tmux is installed but we are NOT inside it --------------------------
    # This is the dangerous case. tmux is there but the user forgot to start it.
    echo ""
    echo -e "${YELLOW}${BOLD}  !! You are not inside a tmux session !!${NC}"
    echo ""
    echo -e "  tmux is installed on this server but you have not started a"
    echo -e "  tmux session. This matters because:"
    echo ""
    echo -e "  ${BOLD}What will happen without tmux:${NC}"
    echo -e "    1. This script starts reconfiguring ${MGMT_INTF}"
    echo -e "    2. Your SSH connection drops (the interface goes down briefly)"
    echo -e "    3. The script continues running but you cannot see it"
    echo -e "    4. You reconnect via SSH but have no way to see what happened"
    echo -e "    5. You do not know if the script finished or failed"
    echo ""
    echo -e "  ${BOLD}What happens with tmux:${NC}"
    echo -e "    1. You start tmux (one command)"
    echo -e "    2. You run this script inside tmux"
    echo -e "    3. Your SSH connection drops as before"
    echo -e "    4. The script keeps running safely inside tmux on the server"
    echo -e "    5. You reconnect via SSH and reattach to see the full output"
    echo ""
    echo -e "${CYAN}${BOLD}  How to start tmux right now:${NC}"
    echo ""
    echo -e "    ${BOLD}1. Exit this script (press Ctrl+C or answer n below)${NC}"
    echo -e "    ${BOLD}2. Start a tmux session:${NC}"
    echo -e "       ${CYAN}tmux new -s cnc-setup${NC}"
    echo -e "       ${CYAN}# A green bar appears at the bottom — tmux is now active${NC}"
    echo -e "    ${BOLD}3. Re-run this script inside tmux:${NC}"
    echo -e "       ${CYAN}sudo ./cnc_network_setup.sh [your original arguments]${NC}"
    echo -e "    ${BOLD}4. If SSH drops during setup, reconnect and run:${NC}"
    echo -e "       ${CYAN}tmux attach -t cnc-setup${NC}"
    echo -e "       ${CYAN}# You will see the script output as if nothing happened${NC}"
    echo ""
    log WARN "tmux is installed but script is not running inside a tmux session."

    if ! ask_yes_no "Continue WITHOUT tmux protection? (not recommended)"; then
        echo ""
        echo -e "  Good choice. Start tmux with:"
        echo -e "    ${CYAN}tmux new -s cnc-setup${NC}"
        echo -e "  Then re-run this script inside it."
        echo ""
        log INFO "User chose to exit and start tmux. Exiting cleanly."
        exit 0
    fi

    # User chose to continue without tmux — log it and carry on with a warning
    record_warning "User chose to proceed without tmux. Output may be lost if SSH drops."
    log WARN "Proceeding without tmux at user's request."
    echo ""
    echo -e "${YELLOW}  Proceeding without tmux. If your SSH session drops,${NC}"
    echo -e "${YELLOW}  reconnect and check: ${LOG_FILE}${NC}"
    echo ""
}

# =============================================================================
# SSH INTERFACE DETECTION
# =============================================================================

detect_ssh_interface() {
    log SECTION "Detecting SSH Session Interface"

    # Find the local IP this SSH session is connected to
    SSH_LOCAL_IP=$(ss -tnp 2>/dev/null \
        | grep 'ESTAB' \
        | awk '$4 ~ /:22$/ {split($4,a,":"); print a[1]}' \
        | head -1)

    # Fallback: use source IP of the default route
    if [ -z "$SSH_LOCAL_IP" ]; then
        SSH_LOCAL_IP=$(ip route get 8.8.8.8 2>/dev/null \
            | grep -oP 'src \K[0-9.]+' \
            | head -1)
        log INFO "SSH local IP detected via default route fallback: ${SSH_LOCAL_IP}"
    else
        log INFO "SSH local IP detected via ss: ${SSH_LOCAL_IP}"
    fi

    if [ -z "$SSH_LOCAL_IP" ]; then
        record_warning "Could not determine SSH session IP – cannot check for disconnection risk."
        return
    fi

    # Find which interface owns that IP
    SSH_INTF=$(ip addr show \
        | grep -B2 "inet ${SSH_LOCAL_IP}/" \
        | grep -oP '(?<=\d: )\S+(?=:)' \
        | head -1)

    if [ -n "$SSH_INTF" ]; then
        log INFO "SSH session is on interface: ${SSH_INTF} (${SSH_LOCAL_IP})"
    else
        log INFO "SSH local IP ${SSH_LOCAL_IP} found but interface name could not be resolved"
    fi
}

# =============================================================================
# SSH DISCONNECTION WARNING
# Called after mode is resolved so we know exactly what will be touched
# =============================================================================

check_ssh_safety() {
    log SECTION "SSH Disconnection Risk Assessment"

    if [ -z "$SSH_INTF" ]; then
        log WARN "Cannot assess disconnection risk – SSH interface unknown."
        return
    fi

    local at_risk=false
    local risk_reason=""

    if [ "$MODE" = "bridge" ]; then
        # Bridge mode takes down the physical interface to enslave it
        if [ "$SSH_INTF" = "$MGMT_INTF" ]; then
            at_risk=true
            risk_reason="${MGMT_INTF} (your SSH interface) will be enslaved to bridge ${BRIDGE_MGMT}"
        elif [ "$SSH_INTF" = "$DATA_INTF" ]; then
            at_risk=true
            risk_reason="${DATA_INTF} (your SSH interface) will be enslaved to bridge ${BRIDGE_DATA}"
        fi
    elif [ "$MODE" = "sriov" ]; then
        # SRIOV sets sriov_numvfs which may cause a brief driver link reset
        if [ "$SSH_INTF" = "$MGMT_INTF" ] || [ "$SSH_INTF" = "$DATA_INTF" ]; then
            at_risk=true
            risk_reason="SRIOV VF creation on ${SSH_INTF} may cause a brief link reset"
        fi
    fi

    if [ "$at_risk" = false ]; then
        log INFO "PASS – SSH session is on ${SSH_INTF} which is not being reconfigured"
        echo -e "  ${GREEN}[INFO]${NC}  SSH session interface (${SSH_INTF}) is not affected by this setup"
        return
    fi

    # --- At risk — explain clearly what will happen --------------------------
    echo ""
    echo -e "${RED}${BOLD}  !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!${NC}"
    echo -e "${RED}${BOLD}  !!  YOUR SSH SESSION WILL BE INTERRUPTED              !!${NC}"
    echo -e "${RED}${BOLD}  !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!${NC}"
    echo ""
    echo -e "  ${BOLD}Why:${NC} ${risk_reason}"
    echo ""

    if [ "$MODE" = "bridge" ]; then
        echo -e "  ${BOLD}What the script will do:${NC}"
        echo -e "    1. Take down ${SSH_INTF} (your SSH drops here)"
        echo -e "    2. Create bridge ${BRIDGE_MGMT} with the same IP (${MGMT_IP})"
        echo -e "    3. Attach ${SSH_INTF} as a slave to the bridge"
        echo -e "    4. Bring the bridge up with the same IP address"
        echo ""
        echo -e "  ${BOLD}What you should expect:${NC}"
        echo -e "    - SSH drops for approximately 15-30 seconds"
        echo -e "    - Reconnect using the same IP address: ${MGMT_IP%%/*}"
        echo -e "    - If inside tmux, reattach with: ${CYAN}tmux attach -t cnc-setup${NC}"
    else
        echo -e "  ${BOLD}What the script will do:${NC}"
        echo -e "    1. Write VF count to sriov_numvfs on ${SSH_INTF}"
        echo -e "    2. NIC driver may reset the link briefly"
        echo ""
        echo -e "  ${BOLD}What you should expect:${NC}"
        echo -e "    - SSH may drop for a few seconds during VF creation"
        echo -e "    - Reconnect using the same IP address"
        echo -e "    - If inside tmux, reattach with: ${CYAN}tmux attach -t cnc-setup${NC}"
    fi

    echo ""

    if [ -z "$TMUX" ]; then
        echo -e "  ${RED}${BOLD}You are also NOT inside tmux.${NC}"
        echo -e "  If SSH drops you will have no way to see the script output."
        echo -e "  It is strongly recommended to exit now, start tmux, and retry:"
        echo ""
        echo -e "    ${CYAN}tmux new -s cnc-setup${NC}"
        echo -e "    ${CYAN}sudo ./cnc_network_setup.sh [your arguments]${NC}"
        echo ""
    else
        echo -e "  ${GREEN}You are inside tmux – the script will continue running${NC}"
        echo -e "  ${GREEN}even if SSH drops. Reattach with: tmux attach -t cnc-setup${NC}"
    fi

    log WARN "SSH disconnection risk: ${risk_reason}"

    if ! ask_yes_no "Do you understand the session will drop and want to continue?"; then
        log INFO "User aborted at SSH safety check."
        echo ""
        if [ -z "$TMUX" ]; then
            echo -e "  Start tmux first:"
            echo -e "    ${CYAN}tmux new -s cnc-setup${NC}"
            echo -e "    ${CYAN}sudo ./cnc_network_setup.sh [your arguments]${NC}"
        else
            echo -e "  Aborted. Re-run when ready."
        fi
        echo ""
        exit 0
    fi

    log INFO "User acknowledged SSH disconnection risk and confirmed to proceed."
    echo ""
    echo -e "${YELLOW}  Proceeding. If SSH drops, wait ~30 seconds then reconnect.${NC}"
    if [ -n "$TMUX" ]; then
        echo -e "${YELLOW}  Reattach with: tmux attach -t cnc-setup${NC}"
    fi
    echo ""
}

# =============================================================================
# PREFLIGHT
# =============================================================================

preflight() {
    banner "Cisco CNC Network Setup – Rocky Linux"
    log INFO "Log file  : ${LOG_FILE}"
    log INFO "Report    : ${REPORT_FILE}"
    log INFO "Started   : $(date)"
    log INFO "Hostname  : $(hostname -f)"
    log INFO "Kernel    : $(uname -r)"

    if [ "$EUID" -ne 0 ]; then
        echo -e "${RED}ERROR: This script must be run with sudo or as root.${NC}"
        exit 1
    fi

    if ! grep -qi "rocky" /etc/os-release; then
        record_warning "Target OS is Rocky Linux but a different OS was detected – proceeding."
    fi

    local required_tools=(nmcli ip virsh)
    for tool in "${required_tools[@]}"; do
        if command -v "$tool" &>/dev/null; then
            log INFO "PASS – ${tool} is available"
        else
            record_error "Required tool '${tool}' not found – run cnc_precheck.sh first"
        fi
    done

    if [ "${#ERRORS[@]}" -gt 0 ]; then
        echo -e "${RED}  Preflight failed – resolve errors above.${NC}"
        exit 1
    fi

    local interfaces=("$MGMT_INTF")
    if [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ]; then
        interfaces+=("$DATA_INTF")
    fi

    for intf in "${interfaces[@]}"; do
        if ip link show "$intf" &>/dev/null; then
            log INFO "PASS – Interface ${intf} exists"
            if [ "$intf" = "$DATA_INTF" ] && [ "$DATA_INTF_ALLOW_DOWN" = true ]; then
                local carrier
                carrier=$(cat "/sys/class/net/${intf}/carrier" 2>/dev/null || echo 0)
                [ "$carrier" = "1" ] \
                    && log INFO "  ${intf} carrier: up" \
                    || log INFO "  ${intf} carrier: down (allowed by --data-intf-any-state)"
            fi
            local speed
            speed=$(cat "/sys/class/net/${intf}/speed" 2>/dev/null || echo "unknown")
            log INFO "  ${intf} link speed: ${speed} Mbps"
            if [[ "$speed" =~ ^[0-9]+$ ]] && [ "$speed" -lt 10000 ]; then
                record_warning "${intf} reports ${speed} Mbps – CNC requires 10G on data interface"
            fi
        else
            record_error "Interface '${intf}' does not exist"
        fi
    done

    if [ "${#ERRORS[@]}" -gt 0 ]; then
        echo -e "${RED}  Interface validation failed.${NC}"
        exit 1
    fi
}

# =============================================================================
# SRIOV DETECTION AND MODE RESOLUTION
# =============================================================================

interface_supports_sriov() {
    local intf="$1"
    local sriov_path="/sys/class/net/${intf}/device/sriov_totalvfs"

    if [ ! -f "$sriov_path" ]; then
        log INFO "${intf}: sriov_totalvfs not found – SRIOV not supported"
        return 1
    fi

    local max_vfs
    max_vfs=$(cat "$sriov_path" 2>/dev/null)
    if [ -z "$max_vfs" ] || [ "$max_vfs" -eq 0 ]; then
        log INFO "${intf}: sriov_totalvfs is 0 – SRIOV not supported"
        return 1
    fi

    if ! dmesg | grep -iq "IOMMU enabled"; then
        log WARN "${intf}: SRIOV hardware present but IOMMU not active – run cnc_precheck.sh first"
        return 1
    fi

    log INFO "${intf}: SRIOV supported (max VFs: ${max_vfs}, IOMMU: active)"
    return 0
}

resolve_mode() {
    log SECTION "Resolving Network Mode"

    if [ "$FORCE_BRIDGE" = true ]; then
        MODE="bridge"
        log INFO "Mode: BRIDGE (forced via --force-bridge)"
        echo -e "  ${BOLD}Mode: ${CYAN}BRIDGE${NC} (forced)"
        return
    fi

    log INFO "Auto-detecting SRIOV capability..."

    local mgmt_sriov=false
    local data_sriov=false
    local have_data=false

    interface_supports_sriov "$MGMT_INTF" && mgmt_sriov=true
    if [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ]; then
        have_data=true
        interface_supports_sriov "$DATA_INTF" && data_sriov=true
    fi

    if [ "$mgmt_sriov" = true ] && { [ "$have_data" = false ] || [ "$data_sriov" = true ]; }; then
        MODE="sriov"
        if [ "$have_data" = true ]; then
            log INFO "Mode: SRIOV (both interfaces capable)"
        else
            log INFO "Mode: SRIOV (management interface capable; single-interface operation)"
            record_warning "Single-interface SRIOV mode: management and VM traffic share ${MGMT_INTF}"
        fi
        local interfaces=("$MGMT_INTF")
        [ "$have_data" = true ] && interfaces+=("$DATA_INTF")
        for intf in "${interfaces[@]}"; do
            local max_vfs
            max_vfs=$(cat "/sys/class/net/${intf}/device/sriov_totalvfs" 2>/dev/null)
            if [ "$NUM_VFS" -gt "$max_vfs" ]; then
                record_warning "${intf}: capping VFs from ${NUM_VFS} to hardware max ${max_vfs}"
                NUM_VFS="$max_vfs"
            fi
        done
    else
        MODE="bridge"
        if [ "$mgmt_sriov" = false ] && { [ "$have_data" = false ] || [ "$data_sriov" = false ]; }; then
            log INFO "Mode: BRIDGE (neither interface supports SRIOV)"
        elif [ "$mgmt_sriov" = false ]; then
            log INFO "Mode: BRIDGE (fallback – ${MGMT_INTF} does not support SRIOV)"
        else
            log INFO "Mode: BRIDGE (fallback – ${DATA_INTF} does not support SRIOV)"
        fi
        if [ "$have_data" = true ]; then
            record_warning "Fell back to bridge mode – SRIOV not available on all interfaces"
        else
            record_warning "Fell back to bridge mode – SRIOV not available on ${MGMT_INTF}"
        fi
    fi

    echo -e "  ${BOLD}Selected mode: ${CYAN}${MODE}${NC}"
}

# =============================================================================
# BRIDGE CONFIGURATION
# =============================================================================

nmcli_conn_exists() {
    nmcli connection show "$1" &>/dev/null
}

configure_bridge() {
    log SECTION "Configuring Network Bridges"
    log INFO "HOST keeps current IP connectivity on management bridge"
    DATA_BRIDGE_CONFIGURED=false

    configure_single_bridge \
        "$BRIDGE_MGMT" "$MGMT_INTF" \
        "$MGMT_IP" "$MGMT_GW" "$MGMT_DNS" "$MGMT_DOMAIN" "$MGMT_METRIC" \
        "management"

    if [ "$BRIDGE_TOPOLOGY" = "single" ]; then
        log INFO "Bridge topology 'single': only ${BRIDGE_MGMT} is configured"
        return
    fi

    if [ "$BRIDGE_TOPOLOGY" = "vlan-split" ]; then
        configure_single_nic_vlan_split
        DATA_BRIDGE_CONFIGURED=true
        return
    fi

    if [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ]; then
        configure_single_bridge \
            "$BRIDGE_DATA" "$DATA_INTF" \
            "$DATA_IP" "$DATA_GW" "" "" "$DATA_METRIC" \
            "data"
        DATA_BRIDGE_CONFIGURED=true
    elif [ -n "$DATA_VLAN" ]; then
        configure_single_nic_vlan_split
        DATA_BRIDGE_CONFIGURED=true
    else
        log INFO "Single-NIC bridge mode without --data-vlan: only ${BRIDGE_MGMT} is configured"
        if nmcli_conn_exists "$BRIDGE_DATA"; then
            record_warning "${BRIDGE_DATA} already exists from previous runs and was left unchanged"
        fi
    fi
}

configure_single_nic_vlan_split() {
    log STEP "Single-NIC VLAN split: untagged -> ${BRIDGE_MGMT}, VLAN ${DATA_VLAN} -> ${BRIDGE_DATA}"

    local vlan_if="${MGMT_INTF}.${DATA_VLAN}"
    local vlan_conn="${BRIDGE_DATA}-vlan-${DATA_VLAN}"

    if ! nmcli_conn_exists "$BRIDGE_DATA"; then
        nmcli connection add type bridge ifname "$BRIDGE_DATA" con-name "$BRIDGE_DATA" >> "$LOG_FILE" 2>&1
        check_rc $? "Bridge '${BRIDGE_DATA}' created" "Failed to create '${BRIDGE_DATA}'"
    else
        log INFO "Bridge '${BRIDGE_DATA}' already exists – skipping create"
    fi

    if ! nmcli_conn_exists "$vlan_conn"; then
        nmcli connection add type vlan \
            ifname "$vlan_if" dev "$MGMT_INTF" id "$DATA_VLAN" \
            con-name "$vlan_conn" >> "$LOG_FILE" 2>&1
        check_rc $? "VLAN interface '${vlan_if}' created" "Failed to create VLAN interface '${vlan_if}'"
    else
        log INFO "VLAN connection '${vlan_conn}' already exists – skipping create"
    fi

    nmcli connection modify "$vlan_conn" \
        master "$BRIDGE_DATA" slave-type bridge \
        ipv4.method disabled ipv6.method ignore >> "$LOG_FILE" 2>&1
    check_rc $? "${vlan_conn}: attached to ${BRIDGE_DATA}" "Failed to attach ${vlan_conn} to ${BRIDGE_DATA}"

    nmcli connection modify "$BRIDGE_DATA" ipv4.method disabled ipv6.method ignore bridge.stp no >> "$LOG_FILE" 2>&1
    check_rc $? "${BRIDGE_DATA}: configured for VLAN data traffic" "Failed to configure ${BRIDGE_DATA}"

    nmcli connection up "$vlan_conn" >> "$LOG_FILE" 2>&1
    check_rc $? "${vlan_conn}: Connection up" "${vlan_conn}: Failed to come up"

    nmcli connection up "$BRIDGE_DATA" >> "$LOG_FILE" 2>&1
    check_rc $? "${BRIDGE_DATA}: Connection up" "${BRIDGE_DATA}: Failed to come up"
}

configure_single_bridge() {
    local bridge_name="$1"
    local slave_intf="$2"
    local ip_cidr="$3"
    local gateway="$4"
    local dns="$5"
    local domain="$6"
    local metric="$7"
    local role="$8"
    local slave_con_name="${bridge_name}-slave-${slave_intf}"

    if [ -n "$slave_intf" ] && [ "$slave_intf" = "$bridge_name" ]; then
        record_error "Invalid bridge configuration: bridge '${bridge_name}' cannot enslave itself"
        return 1
    fi

    if [ -n "$slave_intf" ]; then
        log STEP "Bridge: ${bridge_name} (${role}) ← ${slave_intf}"
    else
        log STEP "Bridge: ${bridge_name} (${role}) [internal/no physical slave]"
    fi

    if nmcli_conn_exists "$bridge_name"; then
        log INFO "Bridge '${bridge_name}' already exists – skipping create"
    else
        nmcli connection add type bridge ifname "$bridge_name" \
            con-name "$bridge_name" >> "$LOG_FILE" 2>&1
        check_rc $? "Bridge '${bridge_name}' created" "Failed to create '${bridge_name}'"
    fi

    if [ -n "$slave_intf" ]; then
        if nmcli_conn_exists "$slave_con_name"; then
            log INFO "Slave '${slave_con_name}' already exists – skipping create"
        else
            local existing_conn
            existing_conn=$(nmcli -g GENERAL.CONNECTION device show "$slave_intf" 2>/dev/null | head -1)
            if [ -n "$existing_conn" ] && [ "$existing_conn" != "--" ]; then
                log INFO "Detaching '${slave_intf}' from '${existing_conn}'..."
                nmcli connection down   "$existing_conn" >> "$LOG_FILE" 2>&1 || true
                nmcli connection delete "$existing_conn" >> "$LOG_FILE" 2>&1 || true
            fi
            nmcli connection add type bridge-slave ifname "$slave_intf" \
                master "$bridge_name" con-name "$slave_con_name" >> "$LOG_FILE" 2>&1
            check_rc $? "Slave '${slave_con_name}' created" "Failed to create slave"
        fi
    fi

    [ -n "$ip_cidr" ] && {
        nmcli connection modify "$bridge_name" \
            ipv4.addresses "$ip_cidr" ipv4.method manual \
            ipv4.route-metric "$metric" >> "$LOG_FILE" 2>&1
        check_rc $? "${bridge_name}: IP ${ip_cidr} set" "${bridge_name}: Failed to set IP"
    }

    [ -n "$gateway" ] && {
        nmcli connection modify "$bridge_name" ipv4.gateway "$gateway" >> "$LOG_FILE" 2>&1
        check_rc $? "${bridge_name}: GW ${gateway} set" "${bridge_name}: Failed to set GW"
    }

    [ -n "$dns" ] && {
        nmcli connection modify "$bridge_name" ipv4.dns "$dns" >> "$LOG_FILE" 2>&1
        check_rc $? "${bridge_name}: DNS ${dns} set" "${bridge_name}: Failed to set DNS"
    }

    [ -n "$domain" ] && {
        nmcli connection modify "$bridge_name" \
            ipv4.dns-search "$domain" >> "$LOG_FILE" 2>&1
        check_rc $? "${bridge_name}: DNS search '${domain}' set" \
                    "${bridge_name}: Failed to set DNS search"
    }

    # Internal bridge (no host IP): keep it L2-only and prevent DHCP/default route side effects.
    if [ -z "$ip_cidr" ]; then
        nmcli connection modify "$bridge_name" ipv4.method disabled ipv6.method ignore >> "$LOG_FILE" 2>&1
        check_rc $? "${bridge_name}: configured as L2-only bridge (no host IP)" "${bridge_name}: Failed to set L2-only mode"
    fi

    nmcli connection modify "$bridge_name" bridge.stp no >> "$LOG_FILE" 2>&1
    log INFO "${bridge_name}: STP disabled"

    nmcli connection up "$bridge_name" >> "$LOG_FILE" 2>&1
    check_rc $? "${bridge_name}: Connection up" "${bridge_name}: Failed to come up"
}

# =============================================================================
# SRIOV CONFIGURATION
# =============================================================================

configure_sriov() {
    log SECTION "Configuring SRIOV (${NUM_VFS} VFs per interface)"
    log INFO "HOST will NOT configure IP on ${MGMT_INTF} or ${DATA_INTF}"
    log INFO "IP addresses are for documentation only – configured inside the VM"

    local rc_local="/etc/rc.d/rc.local"
    [ ! -f "$rc_local" ] && { echo "#!/bin/bash" > "$rc_local"; log INFO "Created ${rc_local}"; }

    local interfaces=("$MGMT_INTF")
    if [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ]; then
        interfaces+=("$DATA_INTF")
    fi

    for intf in "${interfaces[@]}"; do
        local sriov_line="echo ${NUM_VFS} > /sys/class/net/${intf}/device/sriov_numvfs"
        if grep -qF "$sriov_line" "$rc_local"; then
            log INFO "rc.local entry for ${intf} already present"
        else
            echo "$sriov_line" >> "$rc_local"
            log INFO "Added to rc.local: ${sriov_line}"
        fi
    done

    chmod +x "$rc_local"
    check_rc $? "rc.local executable" "Failed to chmod rc.local"

    systemctl enable rc-local >> "$LOG_FILE" 2>&1
    check_rc $? "rc-local service enabled" "Failed to enable rc-local"

    log STEP "Applying VFs to running kernel"
    for intf in "${interfaces[@]}"; do
        local numvfs_path="/sys/class/net/${intf}/device/sriov_numvfs"
        local current_vfs
        current_vfs=$(cat "$numvfs_path" 2>/dev/null || echo "0")
        if [ "$current_vfs" -eq "$NUM_VFS" ]; then
            log INFO "PASS – ${intf} already has ${NUM_VFS} VFs"
        else
            if [ "$current_vfs" -gt 0 ]; then
                echo 0 > "$numvfs_path" 2>>"$LOG_FILE"
                sleep 1
            fi
            echo "$NUM_VFS" > "$numvfs_path" 2>>"$LOG_FILE"
            check_rc $? "${intf}: ${NUM_VFS} VFs created" "${intf}: Failed to set VFs"
        fi
    done

    [ -n "$MGMT_VLAN" ] && {
        ip link set "$MGMT_INTF" vf 0 vlan "$MGMT_VLAN" >> "$LOG_FILE" 2>&1
        check_rc $? "${MGMT_INTF} VF0: VLAN ${MGMT_VLAN}" "${MGMT_INTF} VF0: VLAN failed"
    }
    [ -n "$DATA_VLAN" ] && [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ] && {
        ip link set "$DATA_INTF" vf 1 vlan "$DATA_VLAN" >> "$LOG_FILE" 2>&1
        check_rc $? "${DATA_INTF} VF1: VLAN ${DATA_VLAN}" "${DATA_INTF} VF1: VLAN failed"
    }

    REBOOT_REQUIRED=true
}

# =============================================================================
# VALIDATION – BRIDGE
# =============================================================================

validate_bridge() {
    log SECTION "Validating Bridge Configuration"

    local bridges=("$BRIDGE_MGMT")
    [ "$DATA_BRIDGE_CONFIGURED" = true ] && bridges+=("$BRIDGE_DATA")

    for bridge in "${bridges[@]}"; do
        log STEP "Checking ${bridge}"

        ip link show "$bridge" &>/dev/null \
            && log INFO "PASS – ${bridge} exists" \
            || { record_error "FAIL – ${bridge} not found"; continue; }

        local state
        state=$(ip link show "$bridge" | grep -oP '(?<=state )\w+')
        [ "$state" = "UP" ] \
            && log INFO "PASS – ${bridge} is UP" \
            || record_error "FAIL – ${bridge} state is '${state}'"

        local ip
        ip=$(ip addr show "$bridge" | grep -oP '(?<=inet )[0-9./]+' | head -1)
        if [ "$bridge" = "$BRIDGE_MGMT" ]; then
            [ -n "$ip" ] \
                && log INFO "PASS – ${bridge} IP: ${ip}" \
                || record_error "FAIL – ${bridge} has no IP"
        else
            [ -n "$ip" ] \
                && log INFO "INFO – ${bridge} host IP: ${ip}" \
                || log INFO "PASS – ${bridge} has no host IP (expected for internal data bridge)"
        fi

        local conn_state
        conn_state=$(nmcli -g GENERAL.STATE connection show "$bridge" 2>/dev/null || echo "unknown")
        echo "$conn_state" | grep -qi "activated" \
            && log INFO "PASS – nmcli: ${bridge} activated" \
            || record_error "FAIL – nmcli: ${bridge} state '${conn_state}'"

        local slaves
        slaves=$(bridge link show | grep "master ${bridge}" | awk '{print $2}' | tr -d ':')
        if [ -n "$slaves" ]; then
            log INFO "PASS – ${bridge} slaves: ${slaves}"
        else
            if [ "$bridge" = "$BRIDGE_DATA" ] && [ -n "$DATA_VLAN" ]; then
                record_warning "${bridge} currently has no active slaves; check VLAN sub-interface ${MGMT_INTF}.${DATA_VLAN}"
            elif [ "$bridge" = "$BRIDGE_DATA" ] && { [ -z "$DATA_INTF" ] || [ "$DATA_INTF" = "$MGMT_INTF" ]; }; then
                log INFO "PASS – ${bridge} currently has no slaves (expected until VM NIC is attached)"
            else
                record_error "FAIL – ${bridge} has no slaves"
            fi
        fi
    done

    if [ -n "$MGMT_GW" ]; then
        log STEP "Ping management gateway: ${MGMT_GW}"
        ping -c 3 -W 2 -I "$BRIDGE_MGMT" "$MGMT_GW" >> "$LOG_FILE" 2>&1 \
            && log INFO "PASS – ${MGMT_GW} reachable" \
            || record_warning "${MGMT_GW} did not respond (ICMP may be filtered)"
    fi

    if [ -n "$MGMT_DNS" ]; then
        log STEP "DNS test via ${MGMT_DNS}"
        nslookup cisco.com "$MGMT_DNS" >> "$LOG_FILE" 2>&1 \
            && log INFO "PASS – DNS working" \
            || record_warning "DNS via ${MGMT_DNS} failed"
    fi

    log STEP "libvirt bridge visibility"
    for bridge in "${bridges[@]}"; do
        if virsh iface-list --all 2>/dev/null | grep -q "$bridge"; then
            log INFO "PASS – ${bridge} visible to libvirt"
        else
            record_warning "${bridge} not in virsh iface-list – restarting libvirtd"
            systemctl restart libvirtd >> "$LOG_FILE" 2>&1 \
                && log INFO "libvirtd restarted"
        fi
    done
}

# =============================================================================
# VALIDATION – SRIOV
# =============================================================================

validate_sriov() {
    log SECTION "Validating SRIOV Configuration"

    local interfaces=("$MGMT_INTF")
    if [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ]; then
        interfaces+=("$DATA_INTF")
    fi

    for intf in "${interfaces[@]}"; do
        log STEP "VFs on ${intf}"
        local numvfs_path="/sys/class/net/${intf}/device/sriov_numvfs"
        if [ -f "$numvfs_path" ]; then
            local actual
            actual=$(cat "$numvfs_path")
            [ "$actual" -eq "$NUM_VFS" ] \
                && log INFO "PASS – ${intf}: ${actual} VFs active" \
                || record_error "FAIL – ${intf}: ${actual} VFs, expected ${NUM_VFS}"
        else
            record_error "FAIL – ${numvfs_path} not found"
        fi

        local vf_entries
        vf_entries=$(ls "/sys/class/net/${intf}/device/" 2>/dev/null | grep '^virtfn')
        if [ -n "$vf_entries" ]; then
            log INFO "VF PCI mappings for ${intf}:"
            while IFS= read -r vf; do
                local pci
                pci=$(readlink -f "/sys/class/net/${intf}/device/${vf}" \
                      | xargs basename 2>/dev/null || echo "unknown")
                log INFO "  ${vf} → ${pci}"
            done <<< "$vf_entries"
        else
            record_warning "No VF PCI entries found for ${intf}"
        fi
    done

    log STEP "PCI device tree"
    virsh nodedev-list --tree >> "$LOG_FILE" 2>&1
    check_rc $? "virsh nodedev-list completed" "virsh nodedev-list failed"
    log INFO "Review log for PCI addresses to use with --host-device in virt-install"
}

# =============================================================================
# GENERATE REPORT
# =============================================================================

generate_report() {
    banner "Final Network Setup Report"

    {
        echo "============================================================"
        echo "  Cisco CNC Network Setup Report"
        echo "  Mode      : ${MODE}$([ "$FORCE_BRIDGE" = true ] && echo " (forced)")"
        echo "  Generated : $(date)"
        echo "  Host      : $(hostname -f)"
        echo "  Kernel    : $(uname -r)"
        echo "  OS        : $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '"')"
        echo "============================================================"
        echo ""
        echo "  Configuration:"
        if [ "$MODE" = "bridge" ]; then
            echo "    Management Bridge : ${BRIDGE_MGMT} ← ${MGMT_INTF} (${MGMT_IP})"
            echo "    Management GW     : ${MGMT_GW}  Metric: ${MGMT_METRIC}"
            [ -n "$MGMT_DNS" ] && \
            echo "    DNS               : ${MGMT_DNS} (search: ${MGMT_DOMAIN})"
            if [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ]; then
                echo "    Data Bridge       : ${BRIDGE_DATA} ← ${DATA_INTF} (${DATA_IP})"
                [ -n "$DATA_GW"   ] && \
                echo "    Data GW           : ${DATA_GW}  Metric: ${DATA_METRIC}"
            elif [ -n "$DATA_VLAN" ]; then
                echo "    Data Bridge       : ${BRIDGE_DATA} (single-NIC VLAN split)"
                echo "    Data VLAN         : ${DATA_VLAN} via ${MGMT_INTF}.${DATA_VLAN}"
                echo "    Traffic split     : untagged -> ${BRIDGE_MGMT}, vlan ${DATA_VLAN} -> ${BRIDGE_DATA}"
            else
                echo "    Data Bridge       : not configured (single-bridge mode)"
            fi
        else
            echo "    Management SRIOV  : ${MGMT_INTF} → ${NUM_VFS} VFs"
            if [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ]; then
                echo "    Data SRIOV        : ${DATA_INTF} → ${NUM_VFS} VFs"
            else
                echo "    Data SRIOV        : (not configured – single-interface mode)"
            fi
            [ -n "$MGMT_VLAN" ] && echo "    Management VLAN   : ${MGMT_VLAN}"
            [ -n "$DATA_VLAN"  ] && [ -n "$DATA_INTF" ] && [ "$DATA_INTF" != "$MGMT_INTF" ] && echo "    Data VLAN         : ${DATA_VLAN}"
            echo "    Intended VM IPs   : mgmt=${MGMT_IP}  data=${DATA_IP}"
            echo "    Note              : IPs configured inside VM, not on host"
        fi
        echo ""
        if [ "${#ERRORS[@]}" -eq 0 ]; then
            echo "  RESULT: ALL CHECKS PASSED"
        else
            echo "  RESULT: ${#ERRORS[@]} ERROR(S) FOUND"
            echo ""
            for e in "${ERRORS[@]}"; do echo "    [ERROR] $e"; done
        fi
        echo ""
        [ "${#WARNINGS[@]}" -gt 0 ] && {
            echo "  Warnings (${#WARNINGS[@]}):"
            for w in "${WARNINGS[@]}"; do echo "    [WARN]  $w"; done
            echo ""
        }
        echo "  Next Steps:"
        if [ "$MODE" = "bridge" ]; then
            echo "    Proceed to virt-install with:"
            echo "      --network bridge=${BRIDGE_MGMT},model=virtio"
            if [ "$DATA_BRIDGE_CONFIGURED" = true ]; then
                echo "      --network bridge=${BRIDGE_DATA},model=virtio"
            else
                echo "      # Optional second NIC only if you later configure a data bridge/VLAN"
            fi
        else
            echo "    1. Reboot to confirm VF persistence"
            echo "    2. Re-run this script after reboot to validate"
            echo "    3. Use PCI addresses from log with virt-install:"
            echo "      --host-device=pci_0000_XX_XX_X"
            echo "      --host-device=pci_0000_XX_XX_X"
        fi
        echo ""
        echo "  Full log : ${LOG_FILE}"
        echo "============================================================"
    } | tee -a "$LOG_FILE" > "$REPORT_FILE"

    echo ""
    echo -e "${CYAN}  Report saved to : ${REPORT_FILE}${NC}"
    echo -e "${CYAN}  Full log at     : ${LOG_FILE}${NC}"
}

# =============================================================================
# REBOOT PROMPT
# =============================================================================

prompt_reboot() {
    if [ "$REBOOT_REQUIRED" = true ]; then
        echo ""
        echo -e "${YELLOW}  A reboot is required to confirm SRIOV VF persistence.${NC}"
        echo -e "${YELLOW}  After reboot, re-run this script to validate.${NC}"
        if ask_yes_no "Reboot now?"; then
            log INFO "User confirmed reboot."
            echo -e "${RED}  Rebooting in 5 seconds... Ctrl+C to cancel.${NC}"
            sleep 5
            reboot
        else
            log INFO "User declined reboot."
            echo -e "${YELLOW}  Reboot manually before running virt-install.${NC}"
        fi
    fi
}

# =============================================================================
# MAIN
# =============================================================================

log_run_start "$@"
parse_args "$@"
check_tmux           # Gate 1 – tmux must be present and active before anything else
autofill_network_settings
preflight            # Gate 2 – tools and interfaces
detect_ssh_interface # Identify which interface carries the SSH session
resolve_mode         # Determine bridge vs SRIOV
check_ssh_safety     # Gate 3 – warn about disconnection now that mode is known

case "$MODE" in
    bridge)
        configure_bridge
        validate_bridge
        ;;
    sriov)
        configure_sriov
        validate_sriov
        ;;
esac

generate_report
prompt_reboot

echo ""
log INFO "Script completed at $(date)"
echo -e "${GREEN}${BOLD}  Done.${NC}"
