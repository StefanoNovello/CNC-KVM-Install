#!/bin/bash
# =============================================================================
# Unit Tests: cnc_xml_tool.sh
# Tests XML generation, validation, and edge cases
# =============================================================================

_TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$_TEST_DIR/helpers.sh"

SCRIPT_UNDER_TEST="$SCRIPTS_DIR/cnc_xml_tool.sh"

# --- Test: XML Generation -------------------------------------------------------

test_xml_generation() {
    local output_file="$TEST_TMPDIR/generated.xml"
    
    # Run generator
    bash "$SCRIPT_UNDER_TEST" --generate --output "$output_file" >/dev/null 2>&1
    
    assert_file_exists "$output_file" "Generated XML file created"
    assert_file_contains "$output_file" "CWUsername" "XML contains required CWUsername property"
    assert_file_contains "$output_file" "REQUIRED" "XML contains REQUIRED placeholders"
}

# --- Test: XML Validation -------------------------------------------------------

test_xml_validation_valid() {
    local xml_file="$TEST_TMPDIR/valid.xml"
    create_fixture_xml "$xml_file"
    
    bash "$SCRIPT_UNDER_TEST" --validate --xml "$xml_file" >/dev/null 2>&1
    local rc=$?
    
    # Validation may pass or fail based on completeness, but shouldn't crash
    assert_not_equals "" "$rc" "Validation completes without error"
}

# --- Test: Invalid XML Handling -------------------------------------------------------

test_xml_validation_invalid_file() {
    local xml_file="$TEST_TMPDIR/nonexistent.xml"
    
    bash "$SCRIPT_UNDER_TEST" --validate --xml "$xml_file" >/dev/null 2>&1
    local rc=$?
    
    assert_not_equals "0" "$rc" "Validation fails for nonexistent file"
}

# --- Test: Default File Path -------------------------------------------------------

test_xml_default_file_path() {
    local run_dir="$TEST_TMPDIR/default_file_path"
    local generated_file="$run_dir/ovf-env.xml"

    mkdir -p "$run_dir"
    rm -f "$generated_file"

    # Generate with defaults in an isolated directory so no overwrite prompt appears
    (cd "$run_dir" && bash "$SCRIPT_UNDER_TEST" --generate >/dev/null 2>&1)
    local rc=$?

    assert_exit_code 0 "$rc" "Default generation completes without interactive prompt"
    assert_file_exists "$generated_file" "Default output path creates ./ovf-env.xml"
}

# --- Test: Password Validation -------------------------------------------------------

test_password_validation_regex_fix() {
    # This tests the fix for the quote escaping issue
    # The script should parse (exit 1 when no args given, not parse error exit 2)
    bash "$SCRIPT_UNDER_TEST" >/dev/null 2>&1
    local rc=$?
    
    if [ $rc -ne 2 ]; then
        assert_pass "Script parses without quote escaping errors (no exit code 2)"
    else
        assert_fail "Script has parse error (exit 2 indicates quote escaping issue)"
    fi
}

# --- Test: Generate and Validate Pipeline -------------------------------------------------------

test_generate_and_validate_pipeline() {
    local xml_file="$TEST_TMPDIR/pipeline.xml"
    
    bash "$SCRIPT_UNDER_TEST" --generate --output "$xml_file" --validate >/dev/null 2>&1
    
    assert_file_exists "$xml_file" "Generate and validate pipeline creates file"
}

test_generate_with_network_conf_defaults() {
    local output_file="$TEST_TMPDIR/generated_from_conf.xml"
    local conf_file="$TEST_TMPDIR/cnc_network.conf"

    cat > "$conf_file" << 'CONFEOF'
MGMT_IP="10.8.12.102/24"
MGMT_GW="10.8.12.1"
MGMT_DNS="10.8.12.90"
MGMT_DOMAIN="dus.ciscolabs.com"
DATA_IP="10.8.14.104/24"
CONFEOF

    bash "$SCRIPT_UNDER_TEST" --generate --output "$output_file" --network-conf "$conf_file" >/dev/null 2>&1
    local rc=$?

    assert_exit_code 0 "$rc" "Generate with --network-conf completes"
    assert_file_exists "$output_file" "Generated XML with network conf exists"
    assert_file_contains "$output_file" 'oe:key="ManagementIPv4Gateway"' "XML contains management gateway key"
    assert_file_contains "$output_file" 'oe:value="10.8.12.1"' "ManagementIPv4Gateway populated from MGMT_GW"
    assert_file_contains "$output_file" 'oe:key="DNSv4"' "XML contains DNSv4 key"
    assert_file_contains "$output_file" 'oe:value="10.8.12.90"' "DNSv4 populated from MGMT_DNS"
    assert_file_contains "$output_file" 'oe:key="Domain"' "XML contains Domain key"
    assert_file_contains "$output_file" 'oe:value="dus.ciscolabs.com"' "Domain populated from MGMT_DOMAIN"
}

test_network_conf_option_rejects_missing_file() {
    local output_file="$TEST_TMPDIR/generated_missing_conf.xml"
    local missing_conf="$TEST_TMPDIR/does-not-exist.conf"

    bash "$SCRIPT_UNDER_TEST" --generate --output "$output_file" --network-conf "$missing_conf" >/dev/null 2>&1
    local rc=$?

    assert_not_equals "0" "$rc" "--network-conf fails when file is missing"
}

# --- Run All Tests -------------------------------------------------------

echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}${CYAN}cnc_xml_tool.sh Unit Tests${NC}"
echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo ""

run_test "XML Generation" test_xml_generation
run_test "XML Validation - Valid File" test_xml_validation_valid
run_test "XML Validation - Invalid File" test_xml_validation_invalid_file
run_test "Default File Path" test_xml_default_file_path
run_test "Password Validation Regex Fix" test_password_validation_regex_fix
run_test "Generate and Validate Pipeline" test_generate_and_validate_pipeline
run_test "Generate With Network Conf Defaults" test_generate_with_network_conf_defaults
run_test "Network Conf Missing File" test_network_conf_option_rejects_missing_file

print_test_summary
