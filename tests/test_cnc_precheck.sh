#!/bin/bash
# =============================================================================
# Unit Tests: cnc_precheck.sh
# Tests CPU, KVM, IOMMU, and package validation checks
# =============================================================================

_TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$_TEST_DIR/helpers.sh"

SCRIPT_UNDER_TEST="$SCRIPTS_DIR/cnc_precheck.sh"

# --- Test: Script Structure -------------------------------------------------------

test_script_requires_root() {
    # Validate source logic so test is deterministic regardless of runner privileges.
    local euid_check_rc=1
    local msg_check_rc=1

    grep -q 'if \[ "\$EUID" -ne 0 \]; then' "$SCRIPT_UNDER_TEST"
    euid_check_rc=$?

    grep -q 'must be run with sudo or as root' "$SCRIPT_UNDER_TEST"
    msg_check_rc=$?

    if [ $euid_check_rc -eq 0 ] && [ $msg_check_rc -eq 0 ]; then
        assert_pass "Script contains explicit root/sudo enforcement check"
    else
        assert_fail "Script missing explicit root/sudo enforcement check"
    fi
}

# --- Test: Log File Structure -------------------------------------------------------

test_log_file_no_timestamp() {
    # Verify log file doesn't include timestamp in name
    grep -q 'LOG_FILE="/var/log/cnc_precheck.log"' "$SCRIPT_UNDER_TEST"
    local rc=$?
    
    if [ $rc -eq 0 ]; then
        assert_pass "Log file uses fixed name without timestamp"
    else
        assert_fail "Log file still includes timestamp in name"
    fi
}

# --- Test: Run Lifecycle Logging -------------------------------------------------------

test_run_lifecycle_markers() {
    # Verify script has start/end logging
    grep -q 'log_run_start' "$SCRIPT_UNDER_TEST"
    local start_rc=$?
    
    grep -q 'trap on_exit EXIT' "$SCRIPT_UNDER_TEST"
    local trap_rc=$?
    
    if [ $start_rc -eq 0 ] && [ $trap_rc -eq 0 ]; then
        assert_pass "Script includes run start/end lifecycle markers"
    else
        assert_fail "Script missing run lifecycle markers"
    fi
}

# --- Test: tmux Guidance Function -------------------------------------------------------

test_tmux_guidance_available() {
    # Verify tmux help flag is available
    bash "$SCRIPT_UNDER_TEST" --tmux-help >/dev/null 2>&1
    local rc=$?
    
    if [ $rc -eq 0 ]; then
        assert_pass "tmux help guidance is available"
    else
        assert_fail "tmux help flag not working"
    fi
}

# --- Test: Helper Functions Defined -------------------------------------------------------

test_helper_functions() {
    local functions=("log" "record_error" "record_warning" "banner" "ask_yes_no")
    
    for func in "${functions[@]}"; do
        grep -q "^${func}()" "$SCRIPT_UNDER_TEST"
        if [ $? -eq 0 ]; then
            assert_pass "Helper function '$func' defined"
        else
            assert_fail "Helper function '$func' missing"
        fi
    done
}

# --- Test: Check Sections Defined -------------------------------------------------------

test_check_sections() {
    local sections=("check_cpu_virt" "check_kvm_modules" "configure_libvirtd")
    
    for section in "${sections[@]}"; do
        grep -q "^${section}()" "$SCRIPT_UNDER_TEST"
        if [ $? -eq 0 ]; then
            assert_pass "Check section '$section' defined"
        else
            assert_fail "Check section '$section' missing"
        fi
    done
}

# --- Test: Report Generation -------------------------------------------------------

test_generate_report_function() {
    grep -q "^generate_report()" "$SCRIPT_UNDER_TEST"
    local rc=$?
    
    if [ $rc -eq 0 ]; then
        assert_pass "Report generation function defined"
    else
        assert_fail "Report generation function missing"
    fi
}

# --- Test: IOMMU Detection -------------------------------------------------------

test_iommu_detection() {
    grep -q "intel_iommu\|amd_iommu" "$SCRIPT_UNDER_TEST"
    local rc=$?
    
    if [ $rc -eq 0 ]; then
        assert_pass "IOMMU detection logic present"
    else
        assert_fail "IOMMU detection logic missing"
    fi
}

# --- Test: reboot Prompt Logic -------------------------------------------------------

test_reboot_prompt() {
    grep -q "prompt_reboot()" "$SCRIPT_UNDER_TEST"
    local rc=$?
    
    if [ $rc -eq 0 ]; then
        assert_pass "Reboot prompt function defined"
    else
        assert_fail "Reboot prompt function missing"
    fi
}

# --- Test: Main Section Present -------------------------------------------------------

test_main_section_present() {
    grep -q "^# MAIN$" "$SCRIPT_UNDER_TEST"
    local grep1=$?
    
    grep -q "preflight" "$SCRIPT_UNDER_TEST"
    local grep2=$?
    
    if [ $grep1 -eq 0 ] && [ $grep2 -eq 0 ]; then
        assert_pass "Main execution section present and calls preflight"
    else
        assert_fail "Main section incomplete"
    fi
}

# --- Run All Tests -------------------------------------------------------

echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}${CYAN}cnc_precheck.sh Unit Tests${NC}"
echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo ""

run_test "Script Requires Root" test_script_requires_root
run_test "Log File No Timestamp" test_log_file_no_timestamp
run_test "Run Lifecycle Markers" test_run_lifecycle_markers
run_test "tmux Guidance Available" test_tmux_guidance_available
run_test "Helper Functions" test_helper_functions
run_test "Check Sections" test_check_sections
run_test "Report Generation" test_generate_report_function
run_test "IOMMU Detection" test_iommu_detection
run_test "Reboot Prompt" test_reboot_prompt
run_test "Main Section" test_main_section_present

print_test_summary
