#!/bin/bash
# =============================================================================
# Unit Tests: cnc_switch_to_sriov.sh
# Tests dedicated bridge cleanup and SR-IOV transition helper script
# =============================================================================

source /home/admin/tests/helpers.sh

test_usage_and_options() {
    bash /home/admin/cnc_switch_to_sriov.sh --help >/dev/null 2>&1
    local rc=$?

    if [ $rc -eq 1 ]; then
        assert_pass "Help option handled correctly"
    else
        assert_fail "Help option not handled"
    fi
}

test_tmux_enforcement_exists() {
    grep -q '^check_tmux()' /home/admin/cnc_switch_to_sriov.sh
    local fn_rc=$?

    grep -q 'Run this script inside tmux' /home/admin/cnc_switch_to_sriov.sh
    local msg_rc=$?

    if [ $fn_rc -eq 0 ] && [ $msg_rc -eq 0 ]; then
        assert_pass "tmux enforcement is present"
    else
        assert_fail "tmux enforcement missing"
    fi
}

test_cleanup_logic_present() {
    grep -q '^cleanup_bridge_state()' /home/admin/cnc_switch_to_sriov.sh
    local cleanup_rc=$?

    grep -q 'Removing stray VF host connections' /home/admin/cnc_switch_to_sriov.sh
    local vf_rc=$?

    if [ $cleanup_rc -eq 0 ] && [ $vf_rc -eq 0 ]; then
        assert_pass "Cleanup logic for bridge and VF host state exists"
    else
        assert_fail "Cleanup logic missing"
    fi
}

test_sriov_hint_output_present() {
    grep -q '^print_vm_install_hints()' /home/admin/cnc_switch_to_sriov.sh
    local fn_rc=$?

    grep -q -- '--mode sriov --mgmt-pci' /home/admin/cnc_switch_to_sriov.sh
    local hint_rc=$?

    if [ $fn_rc -eq 0 ] && [ $hint_rc -eq 0 ]; then
        assert_pass "VM install PCI hint output is present"
    else
        assert_fail "VM install PCI hint output missing"
    fi
}

echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}${CYAN}cnc_switch_to_sriov.sh Unit Tests${NC}"
echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo ""

run_test "Usage and Options" test_usage_and_options
run_test "tmux Enforcement" test_tmux_enforcement_exists
run_test "Cleanup Logic" test_cleanup_logic_present
run_test "PCI Hint Output" test_sriov_hint_output_present

print_test_summary
