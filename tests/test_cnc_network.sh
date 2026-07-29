#!/bin/bash
# =============================================================================
# Unit Tests: cnc_network
# Tests config generation and inline bridge/SR-IOV setup behavior
# =============================================================================

_TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$_TEST_DIR/helpers.sh"

SCRIPT_UNDER_TEST="$SCRIPTS_DIR/cnc_network"

test_usage_and_help() {
    bash "$SCRIPT_UNDER_TEST" --help >/dev/null 2>&1
    local rc=$?

    if [ $rc -eq 1 ]; then
        assert_pass "Help option handled correctly"
    else
        assert_fail "Help option not handled"
    fi
}

test_generates_example_config_without_args() {
    init_test "cnc_network_generate"

    local output_file="$TEST_TMPDIR/cnc_network.conf.example"
    (
        cd "$TEST_TMPDIR" || exit 1
        VAR_LOG_DIR="$TEST_TMPDIR/var/log" bash "$SCRIPT_UNDER_TEST" >/dev/null 2>&1
    )
    local rc=$?

    assert_exit_code 0 $rc "No-arg example generation succeeds"
    assert_file_exists "$output_file" "Example config file created"
    assert_file_contains "$output_file" 'MODE="' "Example config contains MODE"
    assert_file_contains "$output_file" 'MGMT_INTF="' "Example config contains management interface"

    cleanup_test
}

test_bridge_mode_has_inline_functions() {
    # Verify the merged script has all bridge setup functions inline (no delegation)
    grep -q '^configure_bridge()' "$SCRIPT_UNDER_TEST"
    local cfg_bridge=$?

    grep -q '^configure_single_bridge()' "$SCRIPT_UNDER_TEST"
    local cfg_single=$?

    grep -q '^validate_bridge()' "$SCRIPT_UNDER_TEST"
    local val_bridge=$?

    if [ $cfg_bridge -eq 0 ] && [ $cfg_single -eq 0 ] && [ $val_bridge -eq 0 ]; then
        assert_pass "Bridge setup functions are defined inline (no external delegation)"
    else
        assert_fail "Bridge setup functions missing from merged script"
    fi
}

test_sriov_mode_has_inline_functions() {
    # Verify the merged script has all SR-IOV setup functions inline (no delegation)
    grep -q '^configure_sriov()' "$SCRIPT_UNDER_TEST"
    local cfg_sriov=$?

    grep -q '^validate_sriov()' "$SCRIPT_UNDER_TEST"
    local val_sriov=$?

    grep -q '^resolve_mode()' "$SCRIPT_UNDER_TEST"
    local resolve=$?

    if [ $cfg_sriov -eq 0 ] && [ $val_sriov -eq 0 ] && [ $resolve -eq 0 ]; then
        assert_pass "SR-IOV setup functions are defined inline (no external delegation)"
    else
        assert_fail "SR-IOV setup functions missing from merged script"
    fi
}

echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}${CYAN}cnc_network.sh Unit Tests${NC}"
echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo ""

run_test "Usage and Help"              test_usage_and_help
run_test "Generate Example Config"     test_generates_example_config_without_args
run_test "Bridge Inline Functions"     test_bridge_mode_has_inline_functions
run_test "SR-IOV Inline Functions"     test_sriov_mode_has_inline_functions

print_test_summary
