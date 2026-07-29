#!/bin/bash
# =============================================================================
# Unit Tests: cnc_install_vm.sh
# Tests VM extraction, disk creation, and virt-install configuration
# =============================================================================

_TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$_TEST_DIR/helpers.sh"

SCRIPT_UNDER_TEST="$SCRIPTS_DIR/cnc_install_vm.sh"

# --- Test: Argument Parsing -------------------------------------------------------

test_parse_args_missing_required() {
    # Should fail without required args
    bash "$SCRIPT_UNDER_TEST" >/dev/null 2>&1
    local rc=$?
    
    assert_not_equals "0" "$rc" "Missing required arguments triggers error"
}

test_parse_args_accepts_valid() {
    # Should accept valid args and show help (which exits)
    bash "$SCRIPT_UNDER_TEST" --help >/dev/null 2>&1
    local rc=$?
    
    if [ $rc -eq 1 ]; then
        assert_pass "Help option handled correctly"
    else
        assert_fail "Help option not handled"
    fi
}

test_size_profile_from_xml() {
    grep -q '^detect_vm_size_from_xml()' "$SCRIPT_UNDER_TEST"
    local detect_fn_rc=$?

    grep -q 'oe:key="VMSize"' "$SCRIPT_UNDER_TEST"
    local xml_key_rc=$?

    grep -q 'VMSize in XML must be one of: Small, Large, XLarge' "$SCRIPT_UNDER_TEST"
    local error_msg_rc=$?

    if [ $detect_fn_rc -eq 0 ] && [ $xml_key_rc -eq 0 ] && [ $error_msg_rc -eq 0 ]; then
        assert_pass "VM size profile is derived from XML VMSize property"
    else
        assert_fail "XML-based VM size support missing"
    fi
}

test_sriov_mode_requires_pci_addresses() {
    # SRIOV mode without PCI addresses should fail
    bash "$SCRIPT_UNDER_TEST" \
        --tar test.tar.gz \
        --xml test.xml \
        --vmname test \
        --dir /tmp/test \
        --mode sriov >/dev/null 2>&1
    local rc=$?
    
    assert_not_equals "0" "$rc" "SRIOV mode without PCI addresses fails"
}

test_check_signature_option() {
    grep -q -- '--check-signature' "$SCRIPT_UNDER_TEST"
    local usage_rc=$?

    grep -q 'CHECK_SIGNATURE=true' "$SCRIPT_UNDER_TEST"
    local parse_rc=$?

    grep -q '^verify_signature_file()' "$SCRIPT_UNDER_TEST"
    local verify_fn_rc=$?

    if [ $usage_rc -eq 0 ] && [ $parse_rc -eq 0 ] && [ $verify_fn_rc -eq 0 ]; then
        assert_pass "--check-signature option is documented and implemented"
    else
        assert_fail "--check-signature option wiring is incomplete"
    fi
}

# --- Test: Log File Structure -------------------------------------------------------

test_log_file_no_timestamp() {
    # Verify log file doesn't include timestamp in name
    grep -q 'LOG_FILE="/var/log/cnc_install.log"' "$SCRIPT_UNDER_TEST"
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

# --- Test: Helper Functions -------------------------------------------------------

test_helper_functions() {
    local functions=("log" "record_error" "record_warning" "banner" "ask_yes_no" "fatal")
    
    for func in "${functions[@]}"; do
        grep -q "^${func}()" "$SCRIPT_UNDER_TEST"
        if [ $? -eq 0 ]; then
            assert_pass "Helper function '$func' defined"
        else
            assert_fail "Helper function '$func' missing"
        fi
    done
}

# --- Test: VM Configuration Constants -------------------------------------------------------

test_vm_constants() {
    grep -q 'VM_SIZE=""' "$SCRIPT_UNDER_TEST"
    local size_rc=$?

    grep -q 'VM_RAM=131072' "$SCRIPT_UNDER_TEST"
    local xlarge_ram_rc=$?

    grep -q 'VM_VCPUS=24' "$SCRIPT_UNDER_TEST"
    local xlarge_cpu_rc=$?

    grep -q 'VM_RAM=98304' "$SCRIPT_UNDER_TEST"
    local large_ram_rc=$?

    grep -q 'VM_VCPUS=12' "$SCRIPT_UNDER_TEST"
    local large_cpu_rc=$?

    grep -q 'VM_RAM=49152' "$SCRIPT_UNDER_TEST"
    local small_ram_rc=$?

    grep -q 'VM_VCPUS=8' "$SCRIPT_UNDER_TEST"
    local small_cpu_rc=$?

    if [ $size_rc -eq 0 ] && [ $xlarge_ram_rc -eq 0 ] && [ $xlarge_cpu_rc -eq 0 ] \
       && [ $large_ram_rc -eq 0 ] && [ $large_cpu_rc -eq 0 ] \
       && [ $small_ram_rc -eq 0 ] && [ $small_cpu_rc -eq 0 ]; then
        assert_pass "VM size profiles configured correctly"
    else
        assert_fail "VM size profiles not set properly"
    fi
}

# --- Test: Bridge Names Match Network Setup -------------------------------------------------------

test_bridge_names_match() {
    grep -q 'BRIDGE_MGMT="intMgmt"' "$SCRIPT_UNDER_TEST"
    local mgmt=$?
    
    grep -q 'BRIDGE_DATA="intData"' "$SCRIPT_UNDER_TEST"
    local data=$?
    
    if [ $mgmt -eq 0 ] && [ $data -eq 0 ]; then
        assert_pass "Bridge names match cnc_network"
    else
        assert_fail "Bridge names don't match"
    fi
}

# --- Test: Disk Size Configuration -------------------------------------------------------

test_disk_sizes() {
    grep -q 'DISK3_SIZE="20G"' "$SCRIPT_UNDER_TEST"
    local d3=$?
    
    grep -q 'DISK4_SIZE="485G"' "$SCRIPT_UNDER_TEST"
    local d4=$?
    
    grep -q 'DISK6_SIZE="15G"' "$SCRIPT_UNDER_TEST"
    local d6=$?
    
    if [ $d3 -eq 0 ] && [ $d4 -eq 0 ] && [ $d6 -eq 0 ]; then
        assert_pass "Disk sizes configured"
    else
        assert_fail "Disk sizes not configured"
    fi
}

test_iso_generation_matches_cisco_guidance() {
    grep -q 'mkisofs -R -relaxed-filenames -joliet-long -iso-level 3 -l' "$SCRIPT_UNDER_TEST"
    local doc_rc=$?

    grep -q 'ovf-env.xml' "$SCRIPT_UNDER_TEST"
    local xml_rc=$?

    grep -q 'iso_tool="mkisofs"' "$SCRIPT_UNDER_TEST"
    local tool_rc=$?

    grep -q '\-relaxed-filenames' "$SCRIPT_UNDER_TEST"
    local flags_rc=$?

    if [ $doc_rc -eq 0 ] && [ $xml_rc -eq 0 ] && [ $tool_rc -eq 0 ] && [ $flags_rc -eq 0 ]; then
        assert_pass "ISO generation matches Cisco mkisofs guidance"
    else
        assert_fail "ISO generation does not match Cisco guidance"
    fi
}

test_iso_post_build_verification_present() {
    grep -q '^verify_iso_contents()' "$SCRIPT_UNDER_TEST"
    local fn_rc=$?

    grep -q 'isoinfo -R -i' "$SCRIPT_UNDER_TEST"
    local isoinfo_rc=$?

    grep -q 'Generated ISO does not contain root-level ovf-env.xml' "$SCRIPT_UNDER_TEST"
    local content_rc=$?

    if [ $fn_rc -eq 0 ] && [ $isoinfo_rc -eq 0 ] && [ $content_rc -eq 0 ]; then
        assert_pass "Post-build ISO verification is present"
    else
        assert_fail "Post-build ISO verification missing"
    fi
}

# --- Test: Usage Text Backslash Escaping Fix -------------------------------------------------------

test_usage_backslash_escaping() {
    # This tests that the usage function has proper backslash escaping
    # If this runs without parse error, the fix worked
    bash "$SCRIPT_UNDER_TEST" --help >/dev/null 2>&1
    local rc=$?
    
    if [ $rc -eq 1 ]; then
        assert_pass "Usage function parses without backslash escaping errors"
    else
        assert_fail "Usage function parsing may be broken"
    fi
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

# --- Test: Mode Detection Logic -------------------------------------------------------

test_mode_detection() {
    grep -q "detect_mode()" "$SCRIPT_UNDER_TEST"
    local detect_rc=$?

    grep -q "autodetect_sriov_pcis()" "$SCRIPT_UNDER_TEST"
    local sriov_auto_rc=$?
    
    if [ $detect_rc -eq 0 ] && [ $sriov_auto_rc -eq 0 ]; then
        assert_pass "Mode detection supports auto bridge/SRIOV discovery"
    else
        assert_fail "Mode detection auto-discovery helpers missing"
    fi
}

test_single_bridge_support() {
    grep -q 'No active data bridge detected – VM will be created with management bridge only' "$SCRIPT_UNDER_TEST"
    local warn_rc=$?

    grep -q 'not attached (single-bridge host state detected)' "$SCRIPT_UNDER_TEST"
    local report_rc=$?

    if [ $warn_rc -eq 0 ] && [ $report_rc -eq 0 ]; then
        assert_pass "Single-bridge autodetection is supported"
    else
        assert_fail "Single-bridge autodetection support missing"
    fi
}

# --- Test: Main Section -------------------------------------------------------

test_main_execution() {
    grep -q "parse_args" "$SCRIPT_UNDER_TEST"
    local args=$?
    
    grep -q "preflight" "$SCRIPT_UNDER_TEST"
    local pre=$?
    
    if [ $args -eq 0 ] && [ $pre -eq 0 ]; then
        assert_pass "Main execution sequence present"
    else
        assert_fail "Main execution sequence incomplete"
    fi
}

# --- Run All Tests -------------------------------------------------------

echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}${CYAN}cnc_install_vm.sh Unit Tests${NC}"
echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo ""

run_test "Parse Args - Missing Required" test_parse_args_missing_required
run_test "Parse Args - Valid Arguments" test_parse_args_accepts_valid
run_test "Size Profile From XML" test_size_profile_from_xml
run_test "SRIOV Requires PCI Addresses" test_sriov_mode_requires_pci_addresses
run_test "Check Signature Option" test_check_signature_option
run_test "Log File No Timestamp" test_log_file_no_timestamp
run_test "Run Lifecycle Markers" test_run_lifecycle_markers
run_test "Helper Functions" test_helper_functions
run_test "VM Configuration Constants" test_vm_constants
run_test "Bridge Names Match" test_bridge_names_match
run_test "Disk Sizes Configured" test_disk_sizes
run_test "ISO Generation Guidance" test_iso_generation_matches_cisco_guidance
run_test "ISO Post-Build Verification" test_iso_post_build_verification_present
run_test "Usage Backslash Escaping" test_usage_backslash_escaping
run_test "Report Generation" test_generate_report_function
run_test "Mode Detection" test_mode_detection
run_test "Single Bridge Support" test_single_bridge_support
run_test "Main Execution Sequence" test_main_execution

print_test_summary
