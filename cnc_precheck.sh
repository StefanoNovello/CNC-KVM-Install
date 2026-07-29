#!/bin/bash
# =============================================================================
# Cisco CNC Pre-Installation Validation Script
# Target OS : Rocky Linux (RHEL-compatible)
# Version   : 3.0
# Date      : 2026-06-25
# Changes   : - tmux install and verification added
#             - screen references removed
#             - tmux guidance for first-time users
# =============================================================================

# --- Configuration -----------------------------------------------------------
LOG_FILE="/var/log/cnc_precheck.log"
REPORT_FILE="/var/log/cnc_precheck_report_$(date +%Y%m%d_%H%M%S).txt"
USERNAME="${SUDO_USER:-$(logname 2>/dev/null || echo '')}"
ERRORS=()
WARNINGS=()
REBOOT_REQUIRED=false
IOMMU_ARG="intel_iommu=on"
RUN_START_EPOCH=$(date +%s)
RUN_END_LOGGED=false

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
# TMUX GUIDANCE
# Printed whenever the user needs to understand what tmux is and how to use it
# =============================================================================

print_tmux_guide() {
    echo ""
    echo -e "${CYAN}${BOLD}  What is tmux and why do you need it?${NC}"
    echo -e "  ─────────────────────────────────────────────────────────"
    echo -e "  tmux is a terminal multiplexer. Think of it as a container"
    echo -e "  for your SSH session. If your SSH connection drops — which"
    echo -e "  WILL happen when the network script reconfigures the"
    echo -e "  interface you are connected through — any script running"
    echo -e "  inside tmux keeps running on the server uninterrupted."
    echo -e "  You can then reconnect via SSH and pick up exactly where"
    echo -e "  you left off."
    echo ""
    echo -e "${CYAN}${BOLD}  tmux quick-start (you only need these commands):${NC}"
    echo -e "  ─────────────────────────────────────────────────────────"
    echo -e "  ${BOLD}Start a new session:${NC}"
    echo -e "    tmux new -s cnc-setup"
    echo -e "    ${CYAN}# This creates a named session called 'cnc-setup'${NC}"
    echo -e "    ${CYAN}# You will see a green bar appear at the bottom${NC}"
    echo -e "    ${CYAN}# of your terminal — that means tmux is active${NC}"
    echo ""
    echo -e "  ${BOLD}Run your script inside tmux:${NC}"
    echo -e "    sudo ./cnc_network_setup.sh [your arguments]"
    echo -e "    ${CYAN}# Run this after starting the tmux session above${NC}"
    echo ""
    echo -e "  ${BOLD}If your SSH session drops (expected during network setup):${NC}"
    echo -e "    1. Wait ~30 seconds for the bridge to come up"
    echo -e "    2. SSH back in: ssh user@<same-ip-address>"
    echo -e "    3. Reattach to your session:"
    echo -e "       tmux attach -t cnc-setup"
    echo -e "    ${CYAN}# You will see your script output exactly as it was${NC}"
    echo ""
    echo -e "  ${BOLD}When the script finishes, exit tmux normally:${NC}"
    echo -e "    exit"
    echo -e "    ${CYAN}# Or press Ctrl+D${NC}"
    echo -e "  ─────────────────────────────────────────────────────────"
    echo ""
}

# =============================================================================
# PREFLIGHT
# =============================================================================

preflight() {
    banner "CNC Pre-Installation Validation – Rocky Linux"
    log INFO "Log file  : $LOG_FILE"
    log INFO "Report    : $REPORT_FILE"
    log INFO "Started   : $(date)"
    log INFO "Hostname  : $(hostname -f)"
    log INFO "Kernel    : $(uname -r)"
    log INFO "User      : $(whoami)"

    if [ "$EUID" -ne 0 ]; then
        echo -e "${RED}ERROR: This script must be run with sudo or as root.${NC}"
        exit 1
    fi

    if ! grep -qi "rocky" /etc/os-release; then
        record_warning "This script targets Rocky Linux. Detected OS may differ – proceeding."
    else
        local rocky_ver
        rocky_ver=$(grep -oP 'VERSION_ID="\K[^"]+' /etc/os-release)
        log INFO "Rocky Linux version: ${rocky_ver}"
        case "$rocky_ver" in
            8.*|9.*) log INFO "PASS – OS version is within supported range (8.x or 9.x)" ;;
            *)       record_warning "OS version ${rocky_ver} is outside documented range (8.x / 9.x)" ;;
        esac
    fi
}

# =============================================================================
# STEP 1 – CPU VIRTUALISATION
# =============================================================================

check_cpu_virt() {
    log SECTION "STEP 1 – CPU Virtualisation Support"

    local cpu_vendor
    cpu_vendor=$(grep -m1 'vendor_id' /proc/cpuinfo | awk '{print $3}')
    log INFO "CPU vendor detected: ${cpu_vendor}"

    if grep -qw 'vmx' /proc/cpuinfo; then
        log INFO "PASS – Intel VT-x (vmx) flag found in /proc/cpuinfo"
        IOMMU_ARG="intel_iommu=on"
    elif grep -qw 'svm' /proc/cpuinfo; then
        log INFO "PASS – AMD-V (svm) flag found in /proc/cpuinfo"
        IOMMU_ARG="amd_iommu=on"
    else
        record_error "FAIL – No virtualisation flag (vmx/svm) found. Check BIOS and ensure VT-x/AMD-V is enabled."
    fi
}

# =============================================================================
# STEP 2 – KVM KERNEL MODULES
# =============================================================================

check_kvm_modules() {
    log SECTION "STEP 2 – KVM Kernel Modules"

    if lsmod | grep -q '^kvm '; then
        log INFO "PASS – kvm module is loaded"
    else
        record_error "FAIL – kvm module is NOT loaded. Attempting to load..."
        modprobe kvm 2>>"$LOG_FILE"
        if lsmod | grep -q '^kvm '; then
            log INFO "kvm module loaded successfully via modprobe"
        else
            record_error "Could not load kvm module. Virtualisation may be disabled in BIOS."
        fi
    fi

    if lsmod | grep -qE '^kvm_intel|^kvm_amd'; then
        log INFO "PASS – CPU-specific KVM module (kvm_intel or kvm_amd) is loaded"
    else
        record_warning "CPU-specific KVM module not loaded. Attempting to load..."
        if grep -qw 'vmx' /proc/cpuinfo; then
            modprobe kvm_intel 2>>"$LOG_FILE" \
                && log INFO "kvm_intel loaded" \
                || record_error "Failed to load kvm_intel"
        elif grep -qw 'svm' /proc/cpuinfo; then
            modprobe kvm_amd 2>>"$LOG_FILE" \
                && log INFO "kvm_amd loaded" \
                || record_error "Failed to load kvm_amd"
        fi
    fi
}

# =============================================================================
# STEP 3 – INSTALL PACKAGES
# =============================================================================

install_packages() {
    log SECTION "STEP 3 – Install Virtualisation Packages"

    log INFO "Refreshing package metadata..."
    dnf makecache -q >> "$LOG_FILE" 2>&1
    check_rc $? "dnf cache refreshed" "dnf makecache failed – check network/repo configuration"

    # --- Mandatory packages --------------------------------------------------
    local packages=(
        virt-install
        virt-viewer
        libvirt
        virt-top
        libguestfs-tools
        bind-utils
    )

    for pkg in "${packages[@]}"; do
        if rpm -q "$pkg" &>/dev/null; then
            log INFO "PASS – ${pkg} is already installed"
        else
            log INFO "Installing ${pkg}..."
            dnf install -y "$pkg" >> "$LOG_FILE" 2>&1
            if rpm -q "$pkg" &>/dev/null; then
                log INFO "PASS – ${pkg} installed successfully"
            else
                record_error "FAIL – ${pkg} could not be installed. Check repo access."
            fi
        fi
    done

    # --- tmux – session safety tool ------------------------------------------
    # Treated as a warning if missing, never a hard error.
    # Required before running cnc_network_setup.sh over SSH.
    log STEP "Session safety tool – tmux"

    if rpm -q tmux &>/dev/null; then
        local tmux_ver
        tmux_ver=$(tmux -V 2>/dev/null || echo "installed")
        log INFO "PASS – tmux is already installed (${tmux_ver})"
    else
        log INFO "tmux not found – installing..."
        dnf install -y tmux >> "$LOG_FILE" 2>&1
        if rpm -q tmux &>/dev/null; then
            local tmux_ver
            tmux_ver=$(tmux -V 2>/dev/null || echo "installed")
            log INFO "PASS – tmux installed successfully (${tmux_ver})"
        else
            record_warning "tmux could not be installed. You must not run " \
                           "cnc_network_setup.sh over SSH without tmux."
        fi
    fi

    # --- Optional: virt-manager via EPEL -------------------------------------
    log STEP "Optional – virt-manager (GUI)"
    if rpm -q virt-manager &>/dev/null; then
        log INFO "PASS – virt-manager is already installed"
    else
        log INFO "virt-manager not in default repos – trying EPEL..."
        if ! rpm -q epel-release &>/dev/null; then
            dnf install -y epel-release >> "$LOG_FILE" 2>&1
            check_rc $? "epel-release installed" "Failed to install epel-release"
        fi
        dnf install -y virt-manager >> "$LOG_FILE" 2>&1
        if rpm -q virt-manager &>/dev/null; then
            log INFO "PASS – virt-manager installed via EPEL"
        else
            record_warning "virt-manager could not be installed (optional – GUI only)."
        fi
    fi

    # --- Optional: Cockpit web UI --------------------------------------------
    log STEP "Optional – Cockpit VM management (web UI)"
    if rpm -q cockpit-machines &>/dev/null; then
        log INFO "PASS – cockpit-machines is already installed"
    else
        log INFO "Installing cockpit and cockpit-machines..."
        dnf install -y cockpit cockpit-machines >> "$LOG_FILE" 2>&1
        if rpm -q cockpit-machines &>/dev/null; then
            systemctl enable --now cockpit.socket >> "$LOG_FILE" 2>&1
            log INFO "PASS – Cockpit installed and enabled."
            log INFO "Access Cockpit at: https://$(hostname -I | awk '{print $1}'):9090"
        else
            record_warning "cockpit-machines could not be installed (optional)."
        fi
    fi
}

# =============================================================================
# STEP 3b – SESSION SAFETY VERIFICATION
# Separate step so it gets its own section in output and report
# =============================================================================

check_session_tools() {
    log SECTION "STEP 3b – Session Safety Verification (tmux)"

    if command -v tmux &>/dev/null; then
        local tmux_ver
        tmux_ver=$(tmux -V 2>/dev/null || echo "unknown version")
        log INFO "PASS – tmux is available: ${tmux_ver}"
        echo ""
        echo -e "${GREEN}  tmux is installed and ready.${NC}"
        echo -e "  Before running cnc_network_setup.sh, start a tmux session:"
        echo ""
        echo -e "    ${BOLD}tmux new -s cnc-setup${NC}"
        echo ""
        echo -e "  Not sure how to use tmux? Run this script with --tmux-help"
        echo -e "  or see the guidance printed at the end of this run."
    else
        record_warning "tmux is not installed. This is required before running the network setup script over SSH."
        echo ""
        echo -e "${RED}${BOLD}  !! tmux is not available !!${NC}"
        echo -e "${YELLOW}  You must not run cnc_network_setup.sh over SSH without tmux.${NC}"
        echo -e "  Install it manually with:"
        echo ""
        echo -e "    ${BOLD}sudo dnf install -y tmux${NC}"
        echo ""
    fi
}

# =============================================================================
# STEP 4 – LIBVIRTD SERVICE
# =============================================================================

configure_libvirtd() {
    log SECTION "STEP 4 – libvirtd Service"

    systemctl enable --now libvirtd >> "$LOG_FILE" 2>&1
    check_rc $? "libvirtd enabled and started" "Failed to enable/start libvirtd"

    local state
    state=$(systemctl is-active libvirtd 2>>"$LOG_FILE")
    if [ "$state" = "active" ]; then
        log INFO "PASS – libvirtd is active (running)"
    else
        record_error "FAIL – libvirtd state is '${state}' – expected 'active'"
    fi
}

# =============================================================================
# STEP 5 – USER GROUPS
# =============================================================================

configure_user_groups() {
    log SECTION "STEP 5 – User Group Membership"

    if [ -z "$USERNAME" ]; then
        record_warning "Could not determine the invoking username. Skipping group assignment."
        return
    fi

    log INFO "Target user: ${USERNAME}"

    for grp in libvirt qemu; do
        if getent group "$grp" &>/dev/null; then
            if id -nG "$USERNAME" | grep -qw "$grp"; then
                log INFO "PASS – ${USERNAME} is already in group ${grp}"
            else
                usermod --append --groups "$grp" "$USERNAME" >> "$LOG_FILE" 2>&1
                check_rc $? "${USERNAME} added to group ${grp}" \
                            "Failed to add ${USERNAME} to group ${grp}"
            fi
        else
            record_warning "Group '${grp}' does not exist – should be created by libvirt package."
        fi
    done
}

# =============================================================================
# STEP 6 – IOMMU
# =============================================================================

configure_iommu() {
    log SECTION "STEP 6 – IOMMU Configuration"

    local iommu_arg="${IOMMU_ARG:-intel_iommu=on}"
    local iommu_in_grub=false
    local iommu_in_dmesg=false

    if dmesg | grep -iq "IOMMU enabled"; then
        log INFO "PASS – IOMMU is active in the running kernel (dmesg confirms)"
        iommu_in_dmesg=true
    else
        log WARN "IOMMU is NOT active in the currently running kernel (dmesg)"
    fi

    local current_args
    current_args=$(grubby --info=DEFAULT 2>>"$LOG_FILE" | grep -i 'args' || true)
    log INFO "Current default kernel args: ${current_args}"

    if echo "$current_args" | grep -qE 'intel_iommu=on|amd_iommu=on'; then
        log INFO "IOMMU kernel argument is present in GRUB config"
        iommu_in_grub=true
    else
        log INFO "IOMMU kernel argument NOT present in GRUB – adding now..."
        grubby --update-kernel=ALL --args="$iommu_arg" >> "$LOG_FILE" 2>&1
        check_rc $? "GRUB updated with ${iommu_arg}" \
                    "grubby failed to update GRUB"
        iommu_in_grub=true
    fi

    if [ "$iommu_in_grub" = true ] && [ "$iommu_in_dmesg" = false ]; then
        record_warning "IOMMU argument present in GRUB but running kernel has not applied it yet. Reboot required."
        REBOOT_REQUIRED=true
    elif [ "$iommu_in_grub" = false ] && [ "$iommu_in_dmesg" = false ]; then
        record_error "IOMMU could not be configured. Manual intervention required."
    elif [ "$iommu_in_grub" = true ] && [ "$iommu_in_dmesg" = true ]; then
        log INFO "PASS – IOMMU fully configured and active. No reboot needed."
    else
        record_warning "Unexpected IOMMU state – dmesg shows active but GRUB arg missing. Logged for review."
    fi
}

# =============================================================================
# STEP 7 – VIRT-HOST-VALIDATE
# =============================================================================

run_virt_validate() {
    log SECTION "STEP 7 – virt-host-validate"

    if ! command -v virt-host-validate &>/dev/null; then
        record_error "virt-host-validate not found. Ensure libvirt is installed."
        return
    fi

    log INFO "Running virt-host-validate..."
    local vhv_output
    vhv_output=$(virt-host-validate 2>&1)
    echo "$vhv_output" >> "$LOG_FILE"

    while IFS= read -r line; do
        if echo "$line" | grep -q "PASS"; then
            echo -e "  ${GREEN}${line}${NC}"
        elif echo "$line" | grep -q "WARN"; then
            echo -e "  ${YELLOW}${line}${NC}"
            record_warning "virt-host-validate: ${line}"
        elif echo "$line" | grep -q "FAIL"; then
            echo -e "  ${RED}${line}${NC}"
            record_error "virt-host-validate: ${line}"
        else
            echo "  $line"
        fi
    done <<< "$vhv_output"

    if echo "$vhv_output" | grep -i "IOMMU" | grep -q "FAIL"; then
        record_error "IOMMU check FAILED in virt-host-validate."
        local iommu_arg="${IOMMU_ARG:-intel_iommu=on}"
        local current_args
        current_args=$(grubby --info=DEFAULT 2>>"$LOG_FILE" | grep -i 'args' || true)
        if echo "$current_args" | grep -qE 'intel_iommu=on|amd_iommu=on'; then
            log INFO "IOMMU arg already in GRUB – skipping duplicate write."
        else
            grubby --update-kernel=ALL --args="$iommu_arg" >> "$LOG_FILE" 2>&1
            check_rc $? "GRUB updated with ${iommu_arg}" \
                        "grubby failed during IOMMU remediation"
        fi
        REBOOT_REQUIRED=true
    fi
}

# =============================================================================
# FINAL REPORT
# =============================================================================

generate_report() {
    banner "Final Validation Report"

    {
        echo "============================================================"
        echo "  Cisco CNC Pre-Installation Report"
        echo "  Generated : $(date)"
        echo "  Host      : $(hostname -f)"
        echo "  Kernel    : $(uname -r)"
        echo "  OS        : $(grep PRETTY_NAME /etc/os-release | cut -d= -f2 | tr -d '"')"
        echo "============================================================"
        echo ""
        if [ "${#ERRORS[@]}" -eq 0 ]; then
            echo "  RESULT: ALL CHECKS PASSED – No errors recorded."
        else
            echo "  RESULT: ${#ERRORS[@]} ERROR(S) FOUND"
            echo ""
            echo "  Errors:"
            for e in "${ERRORS[@]}"; do
                echo "    [ERROR] $e"
            done
        fi
        echo ""
        if [ "${#WARNINGS[@]}" -gt 0 ]; then
            echo "  Warnings (${#WARNINGS[@]}):"
            for w in "${WARNINGS[@]}"; do
                echo "    [WARN]  $w"
            done
        fi
        echo ""
        echo "  Session Safety:"
        if command -v tmux &>/dev/null; then
            echo "    tmux : $(tmux -V 2>/dev/null || echo installed) – READY"
        else
            echo "    tmux : NOT INSTALLED – install before running network setup"
        fi
        echo ""
        if [ "${REBOOT_REQUIRED}" = true ]; then
            echo "  *** REBOOT REQUIRED before proceeding with CNC installation ***"
        fi
        echo ""
        echo "  Full log : $LOG_FILE"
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
    if [ "${REBOOT_REQUIRED}" = true ]; then
        echo ""
        echo -e "${YELLOW}  *** A system reboot is required. ***${NC}"
        echo -e "${YELLOW}  GRUB has been updated but the running kernel has not yet applied the changes.${NC}"
        log INFO "Reboot required – prompting user."
        if ask_yes_no "Do you want to reboot now?"; then
            log INFO "User confirmed reboot. Rebooting in 5 seconds..."
            echo -e "${RED}  Rebooting in 5 seconds... Press Ctrl+C to cancel.${NC}"
            sleep 5
            reboot
        else
            log INFO "User declined reboot."
            echo ""
            echo -e "${YELLOW}  Please run this script again after rebooting to confirm all checks pass.${NC}"
            echo -e "${YELLOW}  Reboot command: sudo reboot${NC}"
        fi
    else
        log INFO "No reboot required."
        echo -e "${GREEN}  No reboot required.${NC}"
    fi
}

# =============================================================================
# TMUX NEXT STEPS
# Always printed at the end so the user knows what to do next
# =============================================================================

print_next_steps() {
    echo ""
    echo -e "${CYAN}${BOLD}============================================================${NC}"
    echo -e "${CYAN}${BOLD}  Next Step: Run the Network Setup Script${NC}"
    echo -e "${CYAN}${BOLD}============================================================${NC}"

    if command -v tmux &>/dev/null; then
        echo ""
        echo -e "  tmux is installed. Before running cnc_network_setup.sh"
        echo -e "  you ${BOLD}must${NC} start a tmux session. Here is exactly what to do:"
        echo ""
        echo -e "  ${BOLD}Step 1 – Start a tmux session:${NC}"
        echo -e "    ${CYAN}tmux new -s cnc-setup${NC}"
        echo -e "    You will see a green bar at the bottom of your terminal."
        echo -e "    That bar confirms tmux is active and protecting your session."
        echo ""
        echo -e "  ${BOLD}Step 2 – Run the network setup inside tmux:${NC}"
        echo -e "    ${CYAN}sudo ./cnc_network_setup.sh --mgmt-intf <iface> ...${NC}"
        echo ""
        echo -e "  ${BOLD}Step 3 – If your SSH session drops during setup:${NC}"
        echo -e "    This is expected when the management interface is reconfigured."
        echo -e "    Wait about 30 seconds, then:"
        echo -e "    ${CYAN}ssh user@<server-ip>${NC}"
        echo -e "    ${CYAN}tmux attach -t cnc-setup${NC}"
        echo -e "    Your script output will be exactly as you left it."
        echo ""
        echo -e "  ${BOLD}Step 4 – When the network script finishes:${NC}"
        echo -e "    Type ${CYAN}exit${NC} or press ${CYAN}Ctrl+D${NC} to leave tmux."
        echo ""
    else
        echo ""
        echo -e "  ${RED}tmux is not installed.${NC}"
        echo -e "  Install it before running the network setup script:"
        echo ""
        echo -e "    ${CYAN}sudo dnf install -y tmux${NC}"
        echo ""
        echo -e "  Then follow these steps:"
        echo -e "    ${CYAN}tmux new -s cnc-setup${NC}"
        echo -e "    ${CYAN}sudo ./cnc_network_setup.sh --mgmt-intf <iface> ...${NC}"
        echo ""
    fi
    echo -e "${CYAN}${BOLD}============================================================${NC}"
    echo ""
}

# =============================================================================
# MAIN
# =============================================================================

log_run_start "$@"

# Handle --tmux-help flag standalone
if [ "${1}" = "--tmux-help" ]; then
    print_tmux_guide
    exit 0
fi

preflight
check_cpu_virt
check_kvm_modules
install_packages
check_session_tools
configure_libvirtd
configure_user_groups
configure_iommu
run_virt_validate
generate_report
prompt_reboot
print_next_steps

echo ""
log INFO "Script completed at $(date)"
echo -e "${GREEN}${BOLD}  Done.${NC}"
