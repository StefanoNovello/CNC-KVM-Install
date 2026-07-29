#!/bin/bash
# =============================================================================
# Cisco CNC VM Installation Script
# Target OS : Rocky Linux (RHEL-compatible)
# Version   : 1.0
# Date      : 2026-06-25
# Purpose   : Extract CNC qcow2 tar, build install directory, generate ISO,
#             create additional disks, and launch VM via virt-install
# =============================================================================
#
# Usage:
#   sudo ./cnc_install_vm.sh \
#       --tar    <path-to-cnc-qcow2.tar.gz> \
#       --xml    <path-to-ovf-env.xml> \
#       --vmname <vm-hostname> \
#       --dir    <install-directory>
#       [--overwrite]
#       [--check-signature]
#       [--mode  bridge|sriov]
#       [--mgmt-pci  pci_0000_XX_XX_X]   # SRIOV only
#       [--data-pci  pci_0000_XX_XX_X]   # SRIOV only
#
# Notes:
#   - --mode is optional. If omitted the script auto-detects based on whether
#     intMgmt/intData bridges exist (bridge mode) or PCI args are supplied
#     (SRIOV mode).
#   - --overwrite destroys the existing VM and install directory if present.
#   - ovf-env.xml MUST be named exactly ovf-env.xml (Cisco requirement).
#     The script enforces this regardless of the filename you supply.
#
# =============================================================================

# --- Log files ---------------------------------------------------------------
LOG_FILE="/var/log/cnc_install.log"
REPORT_FILE="/var/log/cnc_install_report_$(date +%Y%m%d_%H%M%S).txt"

# --- Runtime state -----------------------------------------------------------
ERRORS=()
WARNINGS=()
RUN_START_EPOCH=$(date +%s)
RUN_END_LOGGED=false

# User-supplied inputs
TAR_FILE=""
XML_FILE=""
VM_NAME=""
INSTALL_DIR=""
EXTRACT_DIR=""
OVERWRITE=false
CHECK_SIGNATURE=false
MODE=""           # bridge | sriov | auto-detected if empty
MGMT_PCI=""       # SRIOV management PCI address
DATA_PCI=""       # SRIOV data PCI address
VM_SIZE=""        # Derived from ovf-env.xml Property oe:key="VMSize"

# Additional disk sizes
DISK3_SIZE="20G"
DISK4_SIZE="485G"
DISK6_SIZE="15G"

# Bridge names (must match cnc_network_setup.sh output)
BRIDGE_MGMT="intMgmt"
BRIDGE_DATA="intData"

# Populated at runtime
ROOTFS=""
DOCKERFS=""
EXTRAFS=""
ISO_FILE=""
USE_DATA_BRIDGE=false
NETWORK_LAYOUT=""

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

# Abort the entire script on a fatal error
fatal() {
    echo -e "${RED}${BOLD}  FATAL: $1${NC}"
    log ERROR "FATAL: $1"
    generate_report
    exit 1
}

bridge_exists() {
    ip link show "$1" &>/dev/null
}

bridge_is_up() {
    local state
    state=$(ip link show "$1" 2>/dev/null | grep -oP '(?<=state )\w+' | head -1)
    [ "$state" = "UP" ]
}

bridge_has_members() {
    bridge link show 2>/dev/null | grep -q "master $1"
}

normalize_pci_for_libvirt() {
    local pci="$1"
    echo "$pci" | sed 's/:/_/g; s/\./_/g; s/^/pci_/'
}

verify_iso_contents() {
    local iso_path="$1"

    if ! command -v isoinfo &>/dev/null; then
        record_warning "isoinfo not available; skipping post-build ISO content verification"
        return 0
    fi

    local iso_entries
    iso_entries=$(isoinfo -R -i "$iso_path" -f 2>>"$LOG_FILE" || true)
    if echo "$iso_entries" | grep -qx '/ovf-env.xml'; then
        log INFO "PASS – ISO verification succeeded: root-level ovf-env.xml present"
        return 0
    fi

    record_error "Generated ISO does not contain root-level ovf-env.xml"
    log INFO "ISO contents reported by isoinfo:"
    printf '%s\n' "$iso_entries" >> "$LOG_FILE"
    return 1
}

verify_signature_file() {
    local sig_file="$1"
    local signed_file="$2"
    local signed_dir verifier_script cert_file

    log STEP "Verifying signature for $(basename "$signed_file")"

    signed_dir=$(dirname "$signed_file")

    # Cisco release bundle verification assets
    verifier_script=$(find "$signed_dir" "$(dirname "$TAR_FILE")" -maxdepth 2 -type f -name 'cisco_x509_verify_release.py3' 2>/dev/null | head -1)
    cert_file=$(find "$signed_dir" "$(dirname "$TAR_FILE")" -maxdepth 2 -type f -name 'CW-CCO_RELEASE.cer' 2>/dev/null | head -1)

    if [ -z "$verifier_script" ]; then
        record_warning "Signature file found but cisco_x509_verify_release.py3 not found; skipping verification"
        return 0
    fi

    if [ -z "$cert_file" ]; then
        record_warning "Signature file found but CW-CCO_RELEASE.cer not found; skipping verification"
        return 0
    fi

    # Cisco documented invocation:
    # python cisco_x509_verify_release.py3 -e CW-CCO_RELEASE.cer -i <image> -s <signature> -v dgst -sha512
    if python3 "$verifier_script" \
        -e "$cert_file" \
        -i "$signed_file" \
        -s "$sig_file" \
        -v dgst -sha512 >> "$LOG_FILE" 2>&1; then
        log INFO "PASS – Signature verification succeeded (${sig_file})"
        return 0
    fi

    return 1
}

get_sriov_interfaces_from_rc_local() {
    local rc_local="/etc/rc.d/rc.local"
    [ -f "$rc_local" ] || return 0
    grep -oP '/sys/class/net/\K[^/]+' "$rc_local" 2>/dev/null | awk '!seen[$0]++'
}

get_first_vf_for_interface() {
    local intf="$1"
    local vf_path
    vf_path=$(find "/sys/class/net/${intf}/device" -maxdepth 1 -type l -name 'virtfn*' 2>/dev/null | sort | head -1)
    [ -n "$vf_path" ] || return 1
    basename "$(readlink -f "$vf_path")"
}

get_first_two_vfs_for_interface() {
    local intf="$1"
    find "/sys/class/net/${intf}/device" -maxdepth 1 -type l -name 'virtfn*' 2>/dev/null | sort | head -2 \
        | while IFS= read -r vf_path; do
            basename "$(readlink -f "$vf_path")"
        done
}

autodetect_sriov_pcis() {
    local sriov_ifaces=()
    while IFS= read -r intf; do
        [ -n "$intf" ] && sriov_ifaces+=("$intf")
    done < <(get_sriov_interfaces_from_rc_local)

    if [ "${#sriov_ifaces[@]}" -ge 2 ]; then
        local mgmt_raw data_raw
        mgmt_raw=$(get_first_vf_for_interface "${sriov_ifaces[0]}")
        data_raw=$(get_first_vf_for_interface "${sriov_ifaces[1]}")
        if [ -n "$mgmt_raw" ] && [ -n "$data_raw" ]; then
            MGMT_PCI=$(normalize_pci_for_libvirt "$mgmt_raw")
            DATA_PCI=$(normalize_pci_for_libvirt "$data_raw")
            NETWORK_LAYOUT="sriov-dual"
            return 0
        fi
    elif [ "${#sriov_ifaces[@]}" -eq 1 ]; then
        local vf_list=()
        while IFS= read -r vf_raw; do
            [ -n "$vf_raw" ] && vf_list+=("$vf_raw")
        done < <(get_first_two_vfs_for_interface "${sriov_ifaces[0]}")
        if [ "${#vf_list[@]}" -ge 2 ]; then
            MGMT_PCI=$(normalize_pci_for_libvirt "${vf_list[0]}")
            DATA_PCI=$(normalize_pci_for_libvirt "${vf_list[1]}")
            NETWORK_LAYOUT="sriov-single"
            return 0
        fi
    fi

    return 1
}

# =============================================================================
# ARGUMENT PARSING
# =============================================================================

usage() {
    echo ""
    echo -e "${BOLD}Usage:${NC}"
    echo ""
    echo "  sudo $0 \\"
    echo "      --tar    <cnc-qcow2.tar.gz> \\"
    echo "      --xml    <ovf-env.xml> \\"
    echo "      --vmname <vm-hostname> \\"
    echo "      --dir    <install-directory>"
    echo ""
    echo "  Optional:"
    echo "    --overwrite          Destroy existing VM and directory if present"
    echo "    --check-signature    If a .signature file is found, verify via Cisco x509 tool"
    echo "    --mode bridge        Force bridge mode"
    echo "    --mode sriov         Force SRIOV mode (requires --mgmt-pci and --data-pci)"
    echo "    --mgmt-pci <addr>    PCI address for management VF  (e.g. pci_0000_01_10_0)"
    echo "    --data-pci <addr>    PCI address for data VF        (e.g. pci_0000_01_10_2)"
    echo ""
    echo "  Examples:"
    echo ""
    echo "    Bridge mode (auto-detected):"
    echo "    sudo $0 --tar cnc-7.2.0.tar.gz --xml ovf-env.xml \\"
    echo "            --vmname node-svm --dir /opt/cnc/node-svm"
    echo ""
    echo "    SRIOV mode (explicit):"
    echo "    sudo $0 --tar cnc-7.2.0.tar.gz --xml ovf-env.xml \\"
    echo "            --vmname node-svm --dir /opt/cnc/node-svm \\"
    echo "            --mode sriov \\"
    echo "            --mgmt-pci pci_0000_01_10_0 \\"
    echo "            --data-pci pci_0000_01_10_2"
    echo ""
    echo "    Overwrite existing installation:"
    echo "    sudo $0 --tar cnc-7.2.0.tar.gz --xml ovf-env.xml \\"
    echo "            --vmname node-svm --dir /opt/cnc/node-svm --overwrite"
    echo ""
    exit 1
}

detect_vm_size_from_xml() {
    local xml_path="$1"
    [ -f "$xml_path" ] || return 1

    local xml_vm_size
    xml_vm_size=$(awk '
        /<Property/ && /oe:key="VMSize"/ { in_vm=1 }
        in_vm && match($0, /oe:value="[^"]+"/) {
            v = substr($0, RSTART, RLENGTH)
            sub(/^oe:value="/, "", v)
            sub(/"$/, "", v)
            print v
            exit
        }
        in_vm && />/ && $0 !~ /oe:value=/ { in_vm=0 }
    ' "$xml_path")

    [ -n "$xml_vm_size" ] || return 1
    VM_SIZE="$xml_vm_size"
    return 0
}

apply_vm_size_profile() {
    local size_norm

    if [ -z "$VM_SIZE" ]; then
        VM_SIZ="large"
        record_warning "VMSize not found in XML; defaulting to '${VM_SIZE}'"
    fi

    size_norm=$(echo "$VM_SIZE" | tr '[:upper:]' '[:lower:]')
    VM_SIZE="$size_norm"

    case "$size_norm" in
        small)
            VM_RAM=49152
            VM_VCPUS=8
            ;;
        large)
            VM_RAM=98304
            VM_VCPUS=12
            ;;
        xlarge)
            VM_RAM=131072
            VM_VCPUS=24
            ;;
        *)
            echo -e "${RED}ERROR: VMSize in XML must be one of: Small, Large, XLarge${NC}"
            usage
            ;;
    esac
}

parse_args() {
    if [ "$#" -lt 1 ]; then
        usage
    fi

    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            --tar)       TAR_FILE="$2";   shift 2 ;;
            --xml)       XML_FILE="$2";   shift 2 ;;
            --vmname)    VM_NAME="$2";    shift 2 ;;
            --dir)       INSTALL_DIR="$2";shift 2 ;;
            --overwrite) OVERWRITE=true;  shift ;;
            --check-signature) CHECK_SIGNATURE=true; shift ;;
            --mode)      MODE="$2";       shift 2 ;;
            --mgmt-pci)  MGMT_PCI="$2";  shift 2 ;;
            --data-pci)  DATA_PCI="$2";  shift 2 ;;
            --help|-h)   usage ;;
            *) echo -e "${RED}Unknown argument: $1${NC}"; usage ;;
        esac
    done

    # Required args
    local missing=()
    [ -z "$TAR_FILE"    ] && missing+=("--tar")
    [ -z "$XML_FILE"    ] && missing+=("--xml")
    [ -z "$VM_NAME"     ] && missing+=("--vmname")
    [ -z "$INSTALL_DIR" ] && missing+=("--dir")

    if [ "${#missing[@]}" -gt 0 ]; then
        echo -e "${RED}ERROR: Missing required arguments: ${missing[*]}${NC}"
        usage
    fi

    # Validate mode value if supplied
    if [ -n "$MODE" ] && [ "$MODE" != "bridge" ] && [ "$MODE" != "sriov" ]; then
        echo -e "${RED}ERROR: --mode must be 'bridge' or 'sriov'${NC}"
        usage
    fi

    # SRIOV mode requires PCI addresses
    if [ "$MODE" = "sriov" ]; then
        if [ -z "$MGMT_PCI" ] || [ -z "$DATA_PCI" ]; then
            echo -e "${RED}ERROR: --mode sriov requires both --mgmt-pci and --data-pci${NC}"
            usage
        fi
    fi
}

# =============================================================================
# TAR WRAPPING HANDLING
# =============================================================================

is_inner_tar_file() {
    local tar_basename
    tar_basename=$(basename "$1")
    [[ "$tar_basename" == cw-na* ]]
}

reinvoke_with_inner_tar() {
    local inner_tar="$1"
    local script_path depth next_depth
    local -a recurse_args

    depth=${CNC_TAR_RECURSION_DEPTH:-0}
    next_depth=$((depth + 1))
    if [ "$next_depth" -gt 3 ]; then
        fatal "Exceeded recursive tar handling depth while processing ${inner_tar}"
    fi

    script_path=$(readlink -f "$0")

    recurse_args=(
        --tar "$inner_tar"
        --xml "$XML_FILE"
        --vmname "$VM_NAME"
        --dir "$INSTALL_DIR"
    )

    [ "$OVERWRITE" = true ] && recurse_args+=(--overwrite)
    [ "$CHECK_SIGNATURE" = true ] && recurse_args+=(--check-signature)
    [ -n "$MODE" ] && recurse_args+=(--mode "$MODE")
    [ -n "$MGMT_PCI" ] && recurse_args+=(--mgmt-pci "$MGMT_PCI")
    [ -n "$DATA_PCI" ] && recurse_args+=(--data-pci "$DATA_PCI")

    local printable_cmd
    printf -v printable_cmd 'sudo %q ' "$script_path" "${recurse_args[@]}"

    echo ""
    echo -e "  ${CYAN}Detected outer archive. Equivalent inner-tar command:${NC}"
    echo -e "  ${BOLD}${printable_cmd}${NC}"
    echo ""
    log INFO "Equivalent inner-tar command: ${printable_cmd}"
    log INFO "Recursively invoking script with inner tar: ${inner_tar}"

    CNC_TAR_RECURSION_DEPTH="$next_depth" "$script_path" "${recurse_args[@]}"
    exit $?
}

handle_outer_tar_if_needed() {
    log SECTION "Preparing Extraction Workspace"

    # Normalize TAR_FILE to an absolute path
    local tar_dir tar_name
    tar_dir=$(cd "$(dirname "$TAR_FILE")" 2>/dev/null && pwd)
    [ -n "$tar_dir" ] || fatal "Unable to resolve tar directory for ${TAR_FILE}"
    tar_name=$(basename "$TAR_FILE")
    TAR_FILE="${tar_dir}/${tar_name}"

    # Create a temporary extraction directory under the tar filesystem.
    # INSTALL_DIR remains the final destination for qcow2 files.
    EXTRACT_DIR=$(mktemp -d "${tar_dir}/cnc_extract_${VM_NAME}.XXXXXX")
    [ -n "$EXTRACT_DIR" ] || fatal "Failed to create extraction directory under ${tar_dir}"
    log INFO "Extraction staging directory: ${EXTRACT_DIR}"
}

# =============================================================================
# PREFLIGHT CHECKS
# =============================================================================

preflight() {
    banner "Cisco CNC VM Installation – Rocky Linux"
    log INFO "Log file     : ${LOG_FILE}"
    log INFO "Report       : ${REPORT_FILE}"
    log INFO "Started      : $(date)"
    log INFO "Hostname     : $(hostname -f)"
    log INFO "Kernel       : $(uname -r)"
    log INFO "TAR file     : ${TAR_FILE}"
    log INFO "XML file     : ${XML_FILE}"
    log INFO "VM name      : ${VM_NAME}"
    log INFO "Install dir  : ${INSTALL_DIR}"
    log INFO "Mode         : ${MODE:-auto-detect}"
    log INFO "Overwrite    : ${OVERWRITE}"
    log INFO "Sig verify   : ${CHECK_SIGNATURE}"

    # Must be root
    if [ "$EUID" -ne 0 ]; then
        fatal "This script must be run with sudo or as root."
    fi

    # Rocky Linux check
    if ! grep -qi "rocky" /etc/os-release; then
        record_warning "Target OS is Rocky Linux but a different OS was detected – proceeding."
    fi

    # Required tools
    log STEP "Checking required tools"
    local required_tools=(virsh virt-install qemu-img tar)
    for tool in "${required_tools[@]}"; do
        if command -v "$tool" &>/dev/null; then
            log INFO "PASS – ${tool} is available"
        else
            record_error "Required tool '${tool}' not found – run cnc_precheck.sh first"
        fi
    done

    if command -v mkisofs &>/dev/null; then
        log INFO "PASS – mkisofs is available"
    elif command -v genisoimage &>/dev/null; then
        log INFO "PASS – genisoimage is available (mkisofs-compatible)"
    else
        log INFO "mkisofs/genisoimage not found – attempting install..."
        dnf install -y genisoimage >> "$LOG_FILE" 2>&1
        if command -v mkisofs &>/dev/null; then
            log INFO "PASS – mkisofs installed successfully"
        elif command -v genisoimage &>/dev/null; then
            log INFO "PASS – genisoimage installed successfully"
        else
            record_error "mkisofs/genisoimage could not be installed. Try: sudo dnf install -y genisoimage"
        fi
    fi

    if command -v isoinfo &>/dev/null; then
        log INFO "PASS – isoinfo is available for ISO verification"
    else
        record_warning "isoinfo not found – ISO content verification will be skipped"
    fi

    if [ "$CHECK_SIGNATURE" = true ]; then
        if command -v python3 &>/dev/null; then
            log INFO "PASS – python3 is available for signature verification"
        else
            record_error "--check-signature requires python3, but python3 is not installed"
        fi

        if command -v openssl &>/dev/null; then
            log INFO "PASS – openssl is available for signature verification"
        else
            record_error "--check-signature requires openssl, but openssl is not installed"
        fi
    fi

    if [ "${#ERRORS[@]}" -gt 0 ]; then
        fatal "Required tools are missing. Resolve errors and retry."
    fi

    # Validate tar file exists and looks like a tar.gz
    log STEP "Validating input files"
    if [ ! -f "$TAR_FILE" ]; then
        fatal "TAR file not found: ${TAR_FILE}"
    fi
    if ! file "$TAR_FILE" | grep -qiE 'gzip|tar'; then
        record_warning "${TAR_FILE} does not appear to be a gzip tar archive – proceeding anyway"
    fi
    log INFO "PASS – TAR file exists: ${TAR_FILE} ($(du -sh "$TAR_FILE" | cut -f1))"

    # Validate XML file exists
    if [ ! -f "$XML_FILE" ]; then
        fatal "XML file not found: ${XML_FILE}"
    fi

    # Validate XML is well-formed
    if command -v xmllint &>/dev/null; then
        if xmllint --noout "$XML_FILE" >> "$LOG_FILE" 2>&1; then
            log INFO "PASS – XML file is well-formed: ${XML_FILE}"
        else
            record_warning "XML file failed xmllint validation – check ovf-env.xml content"
        fi
    else
        log INFO "xmllint not available – skipping XML validation"
    fi

    # Derive VM resources from XML VMSize property
    if detect_vm_size_from_xml "$XML_FILE"; then
        log INFO "VMSize from XML: ${VM_SIZE}"
    else
        record_warning "VMSize property not found in XML; using default profile"
    fi
    apply_vm_size_profile
    log INFO "Size profile : ${VM_SIZE} (from XML VMSize)"
    log INFO "VM resources : ${VM_RAM} MB RAM, ${VM_VCPUS} vCPU"

    # Validate VM name does not contain spaces or special chars
    if [[ "$VM_NAME" =~ [^a-zA-Z0-9_\-] ]]; then
        fatal "VM name '${VM_NAME}' contains invalid characters. Use only letters, numbers, hyphens, underscores."
    fi

    # Check libvirtd is running
    log STEP "Checking libvirtd"
    if systemctl is-active libvirtd &>/dev/null; then
        log INFO "PASS – libvirtd is active"
    else
        log INFO "libvirtd not active – attempting to start..."
        systemctl start libvirtd >> "$LOG_FILE" 2>&1
        check_rc $? "libvirtd started" "libvirtd could not be started – run cnc_precheck.sh"
    fi
}

# =============================================================================
# MODE DETECTION
# =============================================================================

detect_mode() {
    log SECTION "Network Mode Detection"
    USE_DATA_BRIDGE=false
    NETWORK_LAYOUT=""

    if [ -n "$MODE" ]; then
        log INFO "Mode explicitly set: ${MODE}"
        if [ "$MODE" = "bridge" ] && bridge_exists "$BRIDGE_DATA" && bridge_is_up "$BRIDGE_DATA"; then
            USE_DATA_BRIDGE=true
            NETWORK_LAYOUT="bridge-dual"
        elif [ "$MODE" = "bridge" ]; then
            NETWORK_LAYOUT="bridge-single"
        fi
        echo -e "  ${BOLD}Mode: ${CYAN}${MODE}${NC} (explicit)"
        return
    fi

    # SRIOV: PCI args supplied
    if [ -n "$MGMT_PCI" ] && [ -n "$DATA_PCI" ]; then
        MODE="sriov"
        NETWORK_LAYOUT="sriov-explicit"
        log INFO "Mode: SRIOV (PCI addresses supplied)"
        echo -e "  ${BOLD}Mode: ${CYAN}SRIOV${NC} (detected from --mgmt-pci / --data-pci)"
        return
    fi

    if bridge_exists "$BRIDGE_MGMT"; then
        MODE="bridge"
        if bridge_exists "$BRIDGE_DATA" && bridge_is_up "$BRIDGE_DATA"; then
            USE_DATA_BRIDGE=true
            if bridge_has_members "$BRIDGE_DATA"; then
                NETWORK_LAYOUT="bridge-dual"
            else
                NETWORK_LAYOUT="bridge-vlan-or-internal"
            fi
            log INFO "Mode: BRIDGE (${BRIDGE_MGMT} and ${BRIDGE_DATA} available)"
            echo -e "  ${BOLD}Mode: ${CYAN}BRIDGE${NC} (detected from existing bridge interfaces)"
        else
            NETWORK_LAYOUT="bridge-single"
            log INFO "Mode: BRIDGE (${BRIDGE_MGMT} available; no active data bridge)"
            echo -e "  ${BOLD}Mode: ${CYAN}BRIDGE${NC} (single-bridge detected)"
        fi
        return
    fi

    if autodetect_sriov_pcis; then
        MODE="sriov"
        log INFO "Mode: SRIOV (auto-detected from configured VFs)"
        log INFO "Auto-detected management PCI: ${MGMT_PCI}"
        log INFO "Auto-detected data PCI      : ${DATA_PCI}"
        echo -e "  ${BOLD}Mode: ${CYAN}SRIOV${NC} (auto-detected from host VFs)"
        return
    fi

    fatal "Cannot detect network mode. Run cnc_network_setup.sh first, or supply --mode and PCI args."
}

# =============================================================================
# VALIDATE NETWORK READINESS
# =============================================================================

validate_network() {
    log SECTION "Validating Network Readiness for Mode: ${MODE}"

    if [ "$MODE" = "bridge" ]; then
        local bridges=("$BRIDGE_MGMT")
        [ "$USE_DATA_BRIDGE" = true ] && bridges+=("$BRIDGE_DATA")

        for bridge in "${bridges[@]}"; do
            if ip link show "$bridge" &>/dev/null; then
                local state
                state=$(ip link show "$bridge" | grep -oP '(?<=state )\w+')
                if [ "$state" = "UP" ]; then
                    log INFO "PASS – ${bridge} is UP"
                else
                    record_error "${bridge} exists but state is '${state}' – expected UP"
                fi
            else
                record_error "Bridge '${bridge}' not found. Run cnc_network_setup.sh first."
            fi
        done

        if [ "${#ERRORS[@]}" -gt 0 ]; then
            fatal "Bridge network not ready. Run cnc_network_setup.sh before this script."
        fi

        if [ "$USE_DATA_BRIDGE" = false ]; then
            record_warning "No active data bridge detected – VM will be created with management bridge only"
        fi

    elif [ "$MODE" = "sriov" ]; then
        # Validate PCI address format
        for pci_arg in "$MGMT_PCI" "$DATA_PCI"; do
            if [[ "$pci_arg" =~ ^pci_[0-9a-f]{4}_[0-9a-f]{2}_[0-9a-f]{2}_[0-9a-f]$ ]]; then
                log INFO "PASS – PCI address format valid: ${pci_arg}"
            else
                record_warning "PCI address '${pci_arg}' does not match expected format pci_XXXX_XX_XX_X"
            fi
        done

        # Verify PCI devices are visible to libvirt
        for pci_arg in "$MGMT_PCI" "$DATA_PCI"; do
            if virsh nodedev-list 2>/dev/null | grep -q "$pci_arg"; then
                log INFO "PASS – ${pci_arg} is visible to libvirt"
            else
                record_error "${pci_arg} not found in virsh nodedev-list"
                log INFO "Available PCI devices:"
                virsh nodedev-list 2>/dev/null | grep 'pci_' >> "$LOG_FILE"
            fi
        done

        if [ "${#ERRORS[@]}" -gt 0 ]; then
            fatal "SRIOV PCI devices not ready. Check cnc_network_setup.sh output and reboot if needed."
        fi
    fi
}

# =============================================================================
# HANDLE EXISTING INSTALLATION
# =============================================================================

handle_existing() {
    log SECTION "Checking for Existing Installation"

    local vm_exists=false
    local dir_exists=false

    # Check if VM already exists in libvirt
    if virsh dominfo "$VM_NAME" &>/dev/null; then
        vm_exists=true
        local vm_state
        vm_state=$(virsh domstate "$VM_NAME" 2>/dev/null || echo "unknown")
        log INFO "Existing VM '${VM_NAME}' found – state: ${vm_state}"
    fi

    # Check if install directory exists and has content
    if [ -d "$INSTALL_DIR" ] && [ -n "$(ls -A "$INSTALL_DIR" 2>/dev/null)" ]; then
        dir_exists=true
        log INFO "Existing install directory found: ${INSTALL_DIR}"
    fi

    # Nothing exists – clean start
    if [ "$vm_exists" = false ] && [ "$dir_exists" = false ]; then
        log INFO "No existing installation found – clean install"
        return
    fi

    # Something exists
    if [ "$OVERWRITE" = false ]; then
        echo ""
        echo -e "${YELLOW}${BOLD}  Existing installation detected:${NC}"
        [ "$vm_exists"  = true ] && \
            echo -e "    VM  : '${VM_NAME}' already exists in libvirt"
        [ "$dir_exists" = true ] && \
            echo -e "    Dir : ${INSTALL_DIR} exists and is not empty"
        echo ""
        echo -e "  To overwrite, re-run with ${BOLD}--overwrite${NC}"
        echo -e "  To keep the existing installation, choose n below."
        echo ""

        if ! ask_yes_no "Destroy existing installation and reinstall?"; then
            log INFO "User chose not to overwrite. Exiting."
            echo -e "${YELLOW}  Exiting. Add --overwrite to force reinstall.${NC}"
            exit 0
        fi
    else
        echo ""
        echo -e "${YELLOW}  --overwrite flag set – existing installation will be destroyed.${NC}"
        echo ""
    fi

    # Proceed with teardown
    log INFO "Tearing down existing installation..."

    if [ "$vm_exists" = true ]; then
        local vm_state
        vm_state=$(virsh domstate "$VM_NAME" 2>/dev/null || echo "unknown")

        if [ "$vm_state" = "running" ]; then
            log INFO "Stopping VM '${VM_NAME}'..."
            virsh destroy "$VM_NAME" >> "$LOG_FILE" 2>&1
            check_rc $? "VM '${VM_NAME}' stopped" "Failed to stop VM '${VM_NAME}'"
            sleep 3
        fi

        log INFO "Undefining VM '${VM_NAME}' (removing from libvirt)..."
        virsh undefine "$VM_NAME" --nvram >> "$LOG_FILE" 2>&1 || \
        virsh undefine "$VM_NAME"         >> "$LOG_FILE" 2>&1
        check_rc $? "VM '${VM_NAME}' undefined" "Failed to undefine VM"
    fi

    if [ "$dir_exists" = true ]; then
        log INFO "Removing install directory: ${INSTALL_DIR}"
        rm -rf "$INSTALL_DIR" >> "$LOG_FILE" 2>&1
        check_rc $? "Install directory removed" "Failed to remove ${INSTALL_DIR}"
    fi

    log INFO "Teardown complete"
}

# =============================================================================
# STEP 1 – CREATE INSTALL DIRECTORY AND GENERATE ISO
# =============================================================================

prepare_install_dir() {
    log SECTION "STEP 1 – Prepare Install Directory and Generate ISO"

    # Create fresh install directory
    log STEP "Creating install directory: ${INSTALL_DIR}"
    mkdir -p "$INSTALL_DIR" >> "$LOG_FILE" 2>&1
    check_rc $? "Install directory created: ${INSTALL_DIR}" \
                "Failed to create directory: ${INSTALL_DIR}"

    # Cisco requires the filename passed to mkisofs/genisoimage to be EXACTLY
    # ovf-env.xml. If the input filename differs, create a temp directory and
    # copy it there with the required name.
    log STEP "Preparing ovf-env.xml for ISO generation"
    local xml_basename
    local iso_xml_dir
    local iso_xml_path
    local iso_tmp_dir=""
    xml_basename=$(basename "$XML_FILE")

    if [ "$xml_basename" = "ovf-env.xml" ]; then
        iso_xml_path="$XML_FILE"
        iso_xml_dir=$(dirname "$XML_FILE")
        log INFO "Using provided ovf-env.xml directly: ${iso_xml_path}"
    else
        iso_tmp_dir=$(mktemp -d "${INSTALL_DIR}/ovf-env-iso.XXXXXX")
        [ -n "$iso_tmp_dir" ] || fatal "Failed to create temporary directory for XML rename"

        cp "$XML_FILE" "${iso_tmp_dir}/ovf-env.xml" >> "$LOG_FILE" 2>&1
        check_rc $? "Temporary ovf-env.xml prepared at ${iso_tmp_dir}/ovf-env.xml" \
                    "Failed to prepare temporary ovf-env.xml"

        iso_xml_path="${iso_tmp_dir}/ovf-env.xml"
        iso_xml_dir="$iso_tmp_dir"
        record_warning "Input XML was named '${xml_basename}' – using temporary ovf-env.xml for ISO generation"
        log INFO "Original filename: ${xml_basename} → temporary name: ovf-env.xml"
    fi

    # Show the XML content in the log for traceability
    log INFO "ovf-env.xml contents:"
    cat "$iso_xml_path" >> "$LOG_FILE" 2>&1

    # Generate ISO from ovf-env.xml using the equivalent of Cisco's documented:
    #   mkisofs -R -relaxed-filenames -joliet-long -iso-level 3 -l -o node-svm.iso ovf-env.xml
    # Run from inside the install directory so the ISO contains the exact file
    # name ovf-env.xml at the root of the image.
    log STEP "Generating ISO from ovf-env.xml"
    ISO_FILE="${INSTALL_DIR}/${VM_NAME}.iso"

    local iso_tool
    if command -v mkisofs &>/dev/null; then
        iso_tool="mkisofs"
    else
        iso_tool="genisoimage"
    fi

    log INFO "ISO tool: ${iso_tool}"
    (
        cd "$iso_xml_dir" || exit 1
        "$iso_tool" \
            -R \
            -relaxed-filenames \
            -joliet-long \
            -iso-level 3 \
            -l \
            -o "$ISO_FILE" \
            ovf-env.xml
    ) >> "$LOG_FILE" 2>&1

    check_rc $? "ISO generated: ${ISO_FILE}" "${iso_tool} failed to create ISO"

    if [ -f "$ISO_FILE" ]; then
        local iso_size
        iso_size=$(du -sh "$ISO_FILE" | cut -f1)
        log INFO "ISO file: ${ISO_FILE} (${iso_size})"
    fi

    if [ -n "$iso_tmp_dir" ] && [ -d "$iso_tmp_dir" ]; then
        rm -rf "$iso_tmp_dir" >> "$LOG_FILE" 2>&1 || true
        log INFO "Removed temporary XML directory: ${iso_tmp_dir}"
    fi

    log STEP "Verifying ISO contents"
    verify_iso_contents "$ISO_FILE" || fatal "Generated ISO failed verification. See log."
}

# =============================================================================
# STEP 2 – EXTRACT QCOW2 TAR
# =============================================================================

extract_tar() {
    log SECTION "STEP 2 – Extract CNC qcow2 Package"

    if [ "$CHECK_SIGNATURE" = true ]; then
        local outer_signature
        outer_signature="${TAR_FILE}.signature"
        if [ -f "$outer_signature" ]; then
            verify_signature_file "$outer_signature" "$TAR_FILE" || \
                fatal "Signature verification failed for ${TAR_FILE}"
        else
            log INFO "No signature file found for input tar (${outer_signature}); skipping outer signature verification"
        fi
    fi

    log INFO "Extracting ${TAR_FILE} into ${EXTRACT_DIR}..."
    log INFO "This may take several minutes depending on file size..."

    # Show progress if pv is available, otherwise plain tar
    if command -v pv &>/dev/null; then
        pv "$TAR_FILE" | tar -xz -C "$EXTRACT_DIR" >> "$LOG_FILE" 2>&1
    else
        tar -xvf "$TAR_FILE" -C "$EXTRACT_DIR" >> "$LOG_FILE" 2>&1
    fi
    check_rc $? "TAR extracted to ${EXTRACT_DIR}" "TAR extraction failed"

    # If a signature file exists after first extraction, look for another
    # tarball and extract it as the second stage.
    local signature_file
    signature_file=$(find "$EXTRACT_DIR" -maxdepth 3 -type f -name '*.signature' | head -1)
    if [ -n "$signature_file" ]; then
        log INFO "Signature file detected: ${signature_file}"
        log STEP "Second-stage archive extraction"

        local first_tar_name nested_tar
        first_tar_name=$(basename "$TAR_FILE")
        nested_tar=$(find "$EXTRACT_DIR" -maxdepth 3 -type f \( -name '*.tar.gz' -o -name '*.tgz' -o -name '*.tar' \) ! -name "$first_tar_name" | head -1)

        [ -n "$nested_tar" ] || fatal "Signature file found but no second tar.gz/tar archive discovered"

        if [ "$CHECK_SIGNATURE" = true ]; then
            local nested_tar_base nested_sig
            nested_tar_base=$(basename "$nested_tar")
            nested_sig="$(dirname "$nested_tar")/${nested_tar_base}.signature"
            [ -f "$nested_sig" ] || nested_sig="$signature_file"

            verify_signature_file "$nested_sig" "$nested_tar" || \
                fatal "Signature verification failed for ${nested_tar}"
        else
            log INFO "--check-signature not set; skipping signature verification"
        fi

        log INFO "Second-stage archive: ${nested_tar}"
        if command -v pv &>/dev/null; then
            pv "$nested_tar" | tar -xz -C "$EXTRACT_DIR" >> "$LOG_FILE" 2>&1
        else
            tar -xvf "$nested_tar" -C "$EXTRACT_DIR" >> "$LOG_FILE" 2>&1
        fi
        check_rc $? "Second-stage archive extracted" "Second-stage extraction failed"
    else
        log INFO "No .signature file found after first extraction; single-stage extraction assumed"
    fi

    # Discover the actual qcow2 filenames produced by the extract
    # The docs show two different naming conventions so we detect dynamically
    log STEP "Locating extracted qcow2 files"

    ROOTFS=$(  find "$EXTRACT_DIR" -maxdepth 4 -name '*rootfs*.qcow2'   | head -1)
    DOCKERFS=$(find "$EXTRACT_DIR" -maxdepth 4 -name '*dockerfs*.qcow2' | head -1)
    EXTRAFS=$( find "$EXTRACT_DIR" -maxdepth 4 -name '*extrafs*.qcow2'  | head -1)

    local missing_qcow2=false

    if [ -n "$ROOTFS" ]; then
        log INFO "PASS – rootfs  : $(basename "$ROOTFS")"
    else
        record_error "rootfs qcow2 not found after extraction"
        missing_qcow2=true
    fi

    if [ -n "$DOCKERFS" ]; then
        log INFO "PASS – dockerfs: $(basename "$DOCKERFS")"
    else
        record_error "dockerfs qcow2 not found after extraction"
        missing_qcow2=true
    fi

    if [ -n "$EXTRAFS" ]; then
        log INFO "PASS – extrafs : $(basename "$EXTRAFS")"
    else
        record_error "extrafs qcow2 not found after extraction"
        missing_qcow2=true
    fi

    if [ "$missing_qcow2" = true ]; then
        log INFO "Contents of ${EXTRACT_DIR} after extraction:"
        find "$EXTRACT_DIR" -type f >> "$LOG_FILE"
        fatal "One or more required qcow2 files missing after extraction. See log."
    fi

    # Move qcow2 files from extraction staging into final install directory.
    log STEP "Moving qcow2 files to final install directory"
    mv "$ROOTFS" "$INSTALL_DIR"/ >> "$LOG_FILE" 2>&1
    check_rc $? "Moved rootfs qcow2 to ${INSTALL_DIR}" "Failed to move rootfs qcow2"

    mv "$DOCKERFS" "$INSTALL_DIR"/ >> "$LOG_FILE" 2>&1
    check_rc $? "Moved dockerfs qcow2 to ${INSTALL_DIR}" "Failed to move dockerfs qcow2"

    mv "$EXTRAFS" "$INSTALL_DIR"/ >> "$LOG_FILE" 2>&1
    check_rc $? "Moved extrafs qcow2 to ${INSTALL_DIR}" "Failed to move extrafs qcow2"

    ROOTFS="${INSTALL_DIR}/$(basename "$ROOTFS")"
    DOCKERFS="${INSTALL_DIR}/$(basename "$DOCKERFS")"
    EXTRAFS="${INSTALL_DIR}/$(basename "$EXTRAFS")"

    log INFO "Extraction complete. Install directory contents:"
    ls -lh "$INSTALL_DIR" >> "$LOG_FILE" 2>&1
    ls -lh "$INSTALL_DIR"

    if [ -n "$EXTRACT_DIR" ] && [ -d "$EXTRACT_DIR" ]; then
        rm -rf "$EXTRACT_DIR" >> "$LOG_FILE" 2>&1 || true
        log INFO "Removed extraction staging directory: ${EXTRACT_DIR}"
    fi
}

# =============================================================================
# STEP 3 – CREATE ADDITIONAL DISKS
# =============================================================================

create_disks() {
    log SECTION "STEP 3 – Create Additional Virtual Disks"

    # Disk layout per Cisco documentation:
    #   disk3 = 20G   (additional storage)
    #   disk4 = 485G  (main data volume)
    #   disk6 = 15G   (additional storage)
    # Note: disk numbering follows the Cisco convention which skips disk5
    # as the extrafs qcow2 occupies that slot in the scsi bus order

    declare -A DISKS
    DISKS["disk3"]="$DISK3_SIZE"
    DISKS["disk4"]="$DISK4_SIZE"
    DISKS["disk6"]="$DISK6_SIZE"

    for disk_name in disk3 disk4 disk6; do
        local disk_path="${INSTALL_DIR}/${disk_name}"
        local disk_size="${DISKS[$disk_name]}"

        if [ -f "$disk_path" ]; then
            local existing_size
            existing_size=$(qemu-img info "$disk_path" 2>/dev/null \
                | grep 'virtual size' | awk '{print $3, $4}')
            log INFO "${disk_name} already exists (${existing_size}) – skipping creation"
        else
            log INFO "Creating ${disk_name} (${disk_size})..."
            qemu-img create -f qcow2 "$disk_path" "$disk_size" >> "$LOG_FILE" 2>&1
            check_rc $? "${disk_name} created (${disk_size})" \
                        "Failed to create ${disk_name}"
        fi
    done

    log INFO "Disk summary:"
    for disk_name in disk3 disk4 disk6; do
        local disk_path="${INSTALL_DIR}/${disk_name}"
        if [ -f "$disk_path" ]; then
            local info
            info=$(qemu-img info "$disk_path" 2>/dev/null \
                   | grep 'virtual size' | awk '{print $3, $4}')
            log INFO "  ${disk_name}: ${info} at ${disk_path}"
        fi
    done

    log STEP "Setting image ownership to qemu:qemu"
    chown -R qemu:qemu "$INSTALL_DIR" >> "$LOG_FILE" 2>&1
    check_rc $? "Image directory ownership updated" \
                "Failed to set qemu:qemu ownership on ${INSTALL_DIR}"
}

# =============================================================================
# STEP 4 – INSTALL VM VIA VIRT-INSTALL
# =============================================================================

install_vm() {
    log SECTION "STEP 4 – Install CNC VM via virt-install (mode: ${MODE})"

    # Verify all disk files exist before attempting install
    log STEP "Final disk file verification"
    local all_present=true
    for f in "$ROOTFS" "$DOCKERFS" "$EXTRAFS" \
              "${INSTALL_DIR}/disk3" "${INSTALL_DIR}/disk4" \
              "${INSTALL_DIR}/disk6" "$ISO_FILE"; do
        if [ -f "$f" ]; then
            log INFO "PASS – $(basename "$f") present"
        else
            record_error "Missing required file: $f"
            all_present=false
        fi
    done

    [ "$all_present" = false ] && \
        fatal "One or more required files are missing. See errors above."

    # Check available disk space before launching
    log STEP "Disk space check"
    local avail_gb
    avail_gb=$(df -BG "$INSTALL_DIR" | awk 'NR==2{gsub("G",""); print $4}')
    log INFO "Available space in ${INSTALL_DIR}: ${avail_gb}G"
    if [ "$avail_gb" -lt 100 ]; then
        record_warning "Less than 100G available in ${INSTALL_DIR} – disk4 (485G) is sparse but monitor space"
    fi

    # Build virt-install command based on mode
    # All disk paths use absolute paths to avoid working-directory issues
    log STEP "Building virt-install command"

    local virt_cmd=(
        virt-install
        --connect    qemu:///system
        --virt-type  kvm
        --name       "$VM_NAME"
        --ram        "$VM_RAM"
        --vcpus      "$VM_VCPUS"
        --boot       uefi
        --boot       hd,cdrom
        --os-variant ubuntu-lts-latest
        # Disk order follows Cisco documentation exactly:
        # rootfs, dockerfs, disk3, disk4, extrafs, disk6, cdrom
        --disk "path=${ROOTFS},format=qcow2,bus=scsi"
        --disk "path=${DOCKERFS},format=qcow2,bus=scsi"
        --disk "path=${INSTALL_DIR}/disk3,format=qcow2,bus=scsi"
        --disk "path=${INSTALL_DIR}/disk4,format=qcow2,bus=scsi"
        --disk "path=${EXTRAFS},format=qcow2,bus=scsi"
        --disk "path=${INSTALL_DIR}/disk6,format=qcow2,bus=scsi"
        --disk "path=${ISO_FILE},device=cdrom,bus=scsi"
        --import
        --noautoconsole
        --graphics vnc,listen=0.0.0.0
    )

    if [ "$MODE" = "bridge" ]; then
        virt_cmd+=(
            --network    "bridge=${BRIDGE_MGMT},model=virtio"
        )
        if [ "$USE_DATA_BRIDGE" = true ]; then
            virt_cmd+=(
                --network "bridge=${BRIDGE_DATA},model=virtio"
            )
        fi
    elif [ "$MODE" = "sriov" ]; then
        virt_cmd+=(
            --cpu         host-passthrough
            --host-device "$MGMT_PCI"
            --host-device "$DATA_PCI"
            --debug
        )
    fi

    # Log the full command for traceability before executing
    log INFO "virt-install command:"
    echo "  ${virt_cmd[*]}" | tee -a "$LOG_FILE"
    echo ""

    # Confirm before launching
    echo -e "${YELLOW}  About to launch virt-install. This will create the VM.${NC}"
    if ! ask_yes_no "Proceed with VM installation?"; then
        log INFO "User aborted before virt-install."
        echo -e "${YELLOW}  Aborted. Run the script again when ready.${NC}"
        exit 0
    fi

    log INFO "Launching virt-install..."
    echo ""

    # Run virt-install — NOT backgrounded so we capture exit code
    "${virt_cmd[@]}" 2>&1 | tee -a "$LOG_FILE"
    local virt_rc=${PIPESTATUS[0]}

    check_rc "$virt_rc" \
        "virt-install completed successfully" \
        "virt-install exited with code ${virt_rc}"

    if [ "$virt_rc" -ne 0 ]; then
        fatal "virt-install failed. Review log: ${LOG_FILE}"
    fi
}

# =============================================================================
# STEP 5 – POST-INSTALL VALIDATION
# =============================================================================

validate_install() {
    log SECTION "STEP 5 – Post-Install Validation"

    # Allow a short settle time for the VM to register with libvirt
    sleep 5

    # VM exists in libvirt
    log STEP "Checking VM is defined in libvirt"
    if virsh dominfo "$VM_NAME" >> "$LOG_FILE" 2>&1; then
        log INFO "PASS – VM '${VM_NAME}' is defined in libvirt"
    else
        record_error "VM '${VM_NAME}' not found in libvirt after installation"
        return
    fi

    # VM state
    log STEP "Checking VM state"
    local vm_state
    vm_state=$(virsh domstate "$VM_NAME" 2>/dev/null || echo "unknown")
    log INFO "VM '${VM_NAME}' state: ${vm_state}"

    if [ "$vm_state" = "running" ]; then
        log INFO "PASS – VM is running"
    else
        record_warning "VM state is '${vm_state}' – expected 'running'"
        log INFO "Attempting to start VM..."
        virsh start "$VM_NAME" >> "$LOG_FILE" 2>&1
        check_rc $? "VM started" "Failed to start VM"
    fi

    # VNC access info
    log STEP "VNC console access"
    local vnc_port
    vnc_port=$(virsh vncdisplay "$VM_NAME" 2>/dev/null || echo "unknown")
    if [ -n "$vnc_port" ] && [ "$vnc_port" != "unknown" ]; then
        local host_ip
        host_ip=$(hostname -I | awk '{print $1}')
        log INFO "PASS – VNC available at ${host_ip}${vnc_port}"
        echo -e "  ${CYAN}VNC console: ${host_ip}${vnc_port}${NC}"
        echo -e "  ${CYAN}Connect with any VNC viewer to monitor boot progress${NC}"
    else
        record_warning "VNC display info not available yet – VM may still be starting"
    fi

    # List all VM disks for confirmation
    log STEP "VM disk configuration"
    virsh domblklist "$VM_NAME" 2>/dev/null | tee -a "$LOG_FILE"

    # List VM network interfaces
    log STEP "VM network configuration"
    virsh domiflist "$VM_NAME" 2>/dev/null | tee -a "$LOG_FILE"

    # Auto-start: prompt user whether to enable it
    echo ""
    if ask_yes_no "Enable VM auto-start on host reboot?"; then
        virsh autostart "$VM_NAME" >> "$LOG_FILE" 2>&1
        check_rc $? "VM '${VM_NAME}' set to autostart" "Failed to set autostart"
    else
        log INFO "Autostart not enabled – VM will not start automatically on host reboot"
    fi
}

# =============================================================================
# GENERATE REPORT
# =============================================================================

generate_report() {
    banner "Final Installation Report"

    {
        echo "============================================================"
        echo "  Cisco CNC VM Installation Report"
        echo "  Generated  : $(date)"
        echo "  Host       : $(hostname -f)"
        echo "  Kernel     : $(uname -r)"
        echo "  OS         : $(grep PRETTY_NAME /etc/os-release \
                               | cut -d= -f2 | tr -d '"')"
        echo "============================================================"
        echo ""
        echo "  VM Configuration:"
        echo "    Name         : ${VM_NAME}"
        echo "    RAM          : ${VM_RAM} MB"
        echo "    vCPUs        : ${VM_VCPUS}"
        echo "    Mode         : ${MODE}"
        [ -n "$NETWORK_LAYOUT" ] && echo "    Net layout   : ${NETWORK_LAYOUT}"
        echo "    Install dir  : ${INSTALL_DIR}"
        echo ""
        echo "  Disk Layout:"
        echo "    rootfs       : $(basename "${ROOTFS:-not found}")"
        echo "    dockerfs     : $(basename "${DOCKERFS:-not found}")"
        echo "    disk3        : 20G  (${INSTALL_DIR}/disk3)"
        echo "    disk4        : 485G (${INSTALL_DIR}/disk4)"
        echo "    extrafs      : $(basename "${EXTRAFS:-not found}")"
        echo "    disk6        : 15G  (${INSTALL_DIR}/disk6)"
        echo "    cdrom ISO    : $(basename "${ISO_FILE:-not found}")"
        echo ""
        if [ "$MODE" = "bridge" ]; then
            echo "  Network:"
            echo "    Management   : bridge=${BRIDGE_MGMT} (virtio)"
            if [ "$USE_DATA_BRIDGE" = true ]; then
                echo "    Data         : bridge=${BRIDGE_DATA} (virtio)"
            else
                echo "    Data         : not attached (single-bridge host state detected)"
            fi
        else
            echo "  Network:"
            echo "    Management   : ${MGMT_PCI} (host-passthrough)"
            echo "    Data         : ${DATA_PCI} (host-passthrough)"
        fi
        echo ""
        if [ "${#ERRORS[@]}" -eq 0 ]; then
            echo "  RESULT: INSTALLATION COMPLETED SUCCESSFULLY"
        else
            echo "  RESULT: ${#ERRORS[@]} ERROR(S) ENCOUNTERED"
            echo ""
            for e in "${ERRORS[@]}"; do echo "    [ERROR] $e"; done
        fi
        echo ""
        if [ "${#WARNINGS[@]}" -gt 0 ]; then
            echo "  Warnings (${#WARNINGS[@]}):"
            for w in "${WARNINGS[@]}"; do echo "    [WARN]  $w"; done
            echo ""
        fi
        echo "  Next Steps:"
        echo "    1. Monitor boot via VNC console"
        echo "    2. Allow 15-30 minutes for first boot to complete"
        echo "    3. Log in to Crosswork Network Controller UI"
        echo "    4. Import inventory via Administration > Crosswork Manager"
        echo ""
        echo "  Full log : ${LOG_FILE}"
        echo "============================================================"
    } | tee -a "$LOG_FILE" > "$REPORT_FILE"

    echo ""
    echo -e "${CYAN}  Report saved to : ${REPORT_FILE}${NC}"
    echo -e "${CYAN}  Full log at     : ${LOG_FILE}${NC}"
}

# =============================================================================
# MAIN
# =============================================================================

log_run_start "$@"
parse_args "$@"
handle_outer_tar_if_needed
preflight
detect_mode
validate_network
handle_existing
prepare_install_dir
extract_tar
create_disks
install_vm
validate_install
generate_report

echo ""
log INFO "Script completed at $(date)"
echo -e "${GREEN}${BOLD}  Done.${NC}"
