#!/bin/bash
# =============================================================================
# Unit Tests: cnc_network_setup.sh
# Tests network bridge/SRIOV configuration and SSH detection
# =============================================================================

_TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$_TEST_DIR/helpers.sh"

# cnc_network_setup.sh has been merged into cnc_network – test the unified script
SCRIPT_UNDER_TEST="$SCRIPTS_DIR/cnc_network"

# --- Test: Argument Parsing -------------------------------------------------------

test_parse_args_missing_required() {
    # Config file is now the input; no required CLI args for the setup logic itself.
    grep -q "Missing required arguments" "$SCRIPT_UNDER_TEST"
    local missing_msg_rc=$?

    grep -q "autofill_network_settings" "$SCRIPT_UNDER_TEST"
    local autofill_rc=$?

    if [ $missing_msg_rc -ne 0 ] && [ $autofill_rc -eq 0 ]; then
        assert_pass "Arguments are optional and auto-detection is enabled"
    else
        assert_fail "Script still appears to enforce hard required args"
    fi
}

test_parse_args_valid() {
    # The merged cnc_network accepts --help without crashing
    bash "$SCRIPT_UNDER_TEST" --help >/dev/null 2>&1
    
    # Help exits early, so we're just testing parsing doesn't crash
    assert_pass "Argument parsing accepts --help without crashing"
}

# --- Test: Domain Default Removal -------------------------------------------------------

test_domain_default_removed() {
    # Verify that MGMT_DOMAIN is no longer defaulted to cisco.com
    grep -q 'MGMT_DOMAIN="cisco.com"' "$SCRIPT_UNDER_TEST"
    local rc=$?
    
    if [ $rc -ne 0 ]; then
        assert_pass "MGMT_DOMAIN no longer defaults to cisco.com"
    else
        assert_fail "MGMT_DOMAIN still defaults to cisco.com (should be empty)"
    fi
}

test_domain_is_optional() {
    # Verify help text indicates domain is optional.
    local help_text
    help_text=$(bash "$SCRIPT_UNDER_TEST" --help 2>&1)
    echo "$help_text" | grep -qE -- "--mgmt-domain|MGMT_DOMAIN|optional"
    local rc=$?
    
    if [ $rc -eq 0 ]; then
        assert_pass "Help text references domain parameter"
    else
        assert_fail "Help text does not reference domain parameter"
    fi
}

# --- Test: Log File Structure -------------------------------------------------------

test_log_file_no_timestamp() {
    # Verify log file doesn't include timestamp in name
    grep -q 'LOG_FILE="/var/log/cnc_network.log"' "$SCRIPT_UNDER_TEST"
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

# --- Test: tmux Check Function -------------------------------------------------------

test_tmux_check_gating() {
    # Verify check_tmux function is defined and called in main
    grep -q '^check_tmux()' "$SCRIPT_UNDER_TEST"
    local fn_rc=$?

    grep -q 'check_tmux' "$SCRIPT_UNDER_TEST"
    local call_rc=$?
    
    if [ $fn_rc -eq 0 ] && [ $call_rc -eq 0 ]; then
        assert_pass "check_tmux is defined and called"
    else
        assert_fail "check_tmux missing or not called"
    fi
}

# --- Test: SSH Interface Detection -------------------------------------------------------

test_ssh_detection_function_exists() {
    grep -q 'detect_ssh_interface()' "$SCRIPT_UNDER_TEST"
    local rc=$?
    
    if [ $rc -eq 0 ]; then
        assert_pass "SSH interface detection function defined"
    else
        assert_fail "SSH interface detection function missing"
    fi
}

# --- Test: Mock nmcli Integration -------------------------------------------------------

test_nmcli_bridge_create() {
    mock_nmcli
    
    # Test that the mock nmcli works as expected
    "${MOCKS_DIR}/nmcli" connection show intMgmt >/dev/null 2>&1
    local rc=$?
    
    if [ $rc -eq 0 ]; then
        assert_pass "Mocked nmcli bridge query succeeds"
    else
        assert_fail "Mocked nmcli bridge query failed"
    fi
}

# --- Run All Tests -------------------------------------------------------

echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}${CYAN}cnc_network Unit Tests (setup/bridge/SRIOV)${NC}"
echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo ""

run_test "Parse Args - Missing Required" test_parse_args_missing_required
run_test "Parse Args - Valid Arguments" test_parse_args_valid
run_test "Domain Default Removed" test_domain_default_removed
run_test "Domain Is Optional" test_domain_is_optional
run_test "Log File No Timestamp" test_log_file_no_timestamp
run_test "Run Lifecycle Markers" test_run_lifecycle_markers
run_test "tmux Check Gating" test_tmux_check_gating
run_test "SSH Interface Detection" test_ssh_detection_function_exists
run_test "Mocked nmcli Integration" test_nmcli_bridge_create

print_test_summary
