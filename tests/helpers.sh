#!/bin/bash
# =============================================================================
# Test Helpers and Utilities
# Common functions for all unit tests
# =============================================================================

set -o pipefail

# Resolve script location so paths stay correct regardless of cwd
_HELPERS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
MOCKS_DIR="${_HELPERS_DIR}/mocks"
SCRIPTS_DIR=$(cd "${_HELPERS_DIR}/.." && pwd)

# --- Test State ---------------------------------------------------------------
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0
CURRENT_TEST=""
TEST_LOG_FILE=""

# --- Colors -------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# --- Initialize Test Environment ---------------------------------------------------

init_test() {
    local test_name="$1"
    CURRENT_TEST="$test_name"
    
    # Create isolated temp directory for this test
    TEST_TMPDIR=$(mktemp -d "/tmp/cnc_test_${test_name}_XXXXXX")
    
    # Create mock filesystem
    mkdir -p "$TEST_TMPDIR"/var/log
    mkdir -p "$TEST_TMPDIR"/etc
    mkdir -p "$TEST_TMPDIR"/sys/class/net
    mkdir -p "$TEST_TMPDIR"/proc
    mkdir -p "$TEST_TMPDIR"/opt/cnc
    
    # Create test log
    TEST_LOG_FILE="$TEST_TMPDIR/test.log"
    touch "$TEST_LOG_FILE"
    
    # Export test environment to script being tested
    export TEST_MODE=true
    export TEST_TMPDIR
    export SCRIPTS_DIR
    export PATH="${MOCKS_DIR}:$PATH"
    
    # Override common paths for testing
    export VAR_LOG_DIR="$TEST_TMPDIR/var/log"
    
    echo "  [SETUP] $test_name" | tee -a "$TEST_LOG_FILE" >/dev/null
}

cleanup_test() {
    if [ -n "$TEST_TMPDIR" ] && [ -d "$TEST_TMPDIR" ]; then
        rm -rf "$TEST_TMPDIR"
    fi
}

# --- Assertions ---------------------------------------------------------------

assert_exit_code() {
    local expected=$1
    local actual=$2
    local msg="${3:-Exit code check}"
    
    if [ "$actual" -eq "$expected" ]; then
        assert_pass "$msg (exit=$actual)"
        return 0
    else
        assert_fail "$msg (expected=$expected, got=$actual)"
        return 1
    fi
}

assert_file_exists() {
    local file="$1"
    local msg="${2:-File exists: $file}"
    
    if [ -f "$file" ]; then
        assert_pass "$msg"
        return 0
    else
        assert_fail "$msg"
        return 1
    fi
}

assert_file_contains() {
    local file="$1"
    local pattern="$2"
    local msg="${3:-File contains pattern}"
    
    if grep -q "$pattern" "$file" 2>/dev/null; then
        assert_pass "$msg"
        return 0
    else
        assert_fail "$msg (pattern: $pattern not found in $file)"
        return 1
    fi
}

assert_command_success() {
    local cmd="$1"
    local msg="${2:-Command succeeded}"
    
    if eval "$cmd" >/dev/null 2>&1; then
        assert_pass "$msg"
        return 0
    else
        assert_fail "$msg (command: $cmd)"
        return 1
    fi
}

assert_command_fails() {
    local cmd="$1"
    local msg="${2:-Command failed as expected}"
    
    if ! eval "$cmd" >/dev/null 2>&1; then
        assert_pass "$msg"
        return 0
    else
        assert_fail "$msg (command succeeded when it should fail: $cmd)"
        return 1
    fi
}

assert_equals() {
    local expected="$1"
    local actual="$2"
    local msg="${3:-Values equal}"
    
    if [ "$expected" = "$actual" ]; then
        assert_pass "$msg"
        return 0
    else
        assert_fail "$msg (expected: '$expected', got: '$actual')"
        return 1
    fi
}

assert_not_equals() {
    local val1="$1"
    local val2="$2"
    local msg="${3:-Values not equal}"
    
    if [ "$val1" != "$val2" ]; then
        assert_pass "$msg"
        return 0
    else
        assert_fail "$msg (both were: '$val1')"
        return 1
    fi
}

assert_pass() {
    local msg="$1"
    echo -e "    ${GREEN}✓${NC} $msg" | tee -a "$TEST_LOG_FILE" >/dev/null
    ((TESTS_PASSED++))
    return 0
}

assert_fail() {
    local msg="$1"
    echo -e "    ${RED}✗${NC} $msg" | tee -a "$TEST_LOG_FILE" >/dev/null
    ((TESTS_FAILED++))
    return 1
}

skip_test() {
    local msg="$1"
    echo -e "    ${YELLOW}⊘${NC} $msg" | tee -a "$TEST_LOG_FILE" >/dev/null
    ((TESTS_SKIPPED++))
}

# --- Test Fixtures ---------------------------------------------------------------

create_fixture_xml() {
    local xml_file="$1"
    cat > "$xml_file" << 'XMLEOF'
<?xml version="1.0" encoding="UTF-8"?>
<Environment xmlns="http://schemas.dmtf.org/ovf/environment/1" xmlns:oe="http://schemas.dmtf.org/ovf/environment/1">
  <Entity oe:id="Cisco_CNC">
    <Environment oe:id="CiscoEnv">
      <PropertySection>
        <Property oe:key="CWHostName" oe:value="test-cnc"/>
        <Property oe:key="CWPassword" oe:value="TestPassword123!"/>
        <Property oe:key="ClusterInitiator" oe:value="True"/>
      </PropertySection>
    </Environment>
  </Entity>
</Environment>
XMLEOF
}

create_fixture_invalid_xml() {
    local xml_file="$1"
    cat > "$xml_file" << 'XMLEOF'
<?xml version="1.0" encoding="UTF-8"?>
<Environment>
  <Entity>
    <PropertySection>
      <Property oe:key="CWHostName" oe:value="test-cnc"
    </PropertySection>
  </Entity>
</Environment>
XMLEOF
}

# --- Mocking Utilities ---------------------------------------------------------------

mock_command() {
    local cmd="$1"
    local exit_code="${2:-0}"
    local output="${3:-}"
    
    cat > "${MOCKS_DIR}/$cmd" << MOCK_EOF
#!/bin/bash
[ -n "$output" ] && echo "$output"
exit $exit_code
MOCK_EOF
    
    chmod +x "${MOCKS_DIR}/$cmd"
}

mock_command_output() {
    local cmd="$1"
    local output="$2"
    
    cat > "${MOCKS_DIR}/$cmd" << MOCK_EOF
#!/bin/bash
echo "$output"
exit 0
MOCK_EOF
    
    chmod +x "${MOCKS_DIR}/$cmd"
}

mock_nmcli() {
    cat > "${MOCKS_DIR}/nmcli" << 'MOCK_EOF'
#!/bin/bash
case "$1" in
    connection)
        case "$2" in
            show)
                if [ "$3" = "intMgmt" ]; then
                    echo "NAME  TYPE    DEVICE"
                    echo "intMgmt  bridge  intMgmt"
                    exit 0
                else
                    exit 1
                fi
                ;;
            add)
                exit 0
                ;;
            modify)
                exit 0
                ;;
            up)
                exit 0
                ;;
            delete)
                exit 0
                ;;
            down)
                exit 0
                ;;
            *)
                exit 1
                ;;
        esac
        ;;
    -g)
        echo "intMgmt"
        exit 0
        ;;
    *)
        exit 1
        ;;
esac
MOCK_EOF
    chmod +x "${MOCKS_DIR}/nmcli"
}

mock_ip() {
    cat > "${MOCKS_DIR}/ip" << 'MOCK_EOF'
#!/bin/bash
case "$1" in
    link)
        case "$2" in
            show)
                if [[ "$3" =~ ^(eth0|eth1)$ ]]; then
                    echo "1: $3: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500"
                    echo "    link/ether 00:11:22:33:44:55"
                    exit 0
                else
                    exit 1
                fi
                ;;
            set)
                exit 0
                ;;
            *)
                exit 1
                ;;
        esac
        ;;
    addr)
        case "$2" in
            show)
                echo "1: lo: <LOOPBACK,UP,LOWER_UP>"
                echo "    inet 127.0.0.1/8"
                exit 0
                ;;
            *)
                exit 1
                ;;
        esac
        ;;
    route)
        case "$2" in
            get)
                echo "192.168.1.0/24 dev eth0 src 192.168.1.10"
                exit 0
                ;;
            *)
                exit 1
                ;;
        esac
        ;;
    *)
        exit 1
        ;;
esac
MOCK_EOF
    chmod +x "${MOCKS_DIR}/ip"
}

mock_virsh() {
    cat > "${MOCKS_DIR}/virsh" << 'MOCK_EOF'
#!/bin/bash
case "$1" in
    iface-list)
        echo "Name                 State    Active"
        echo "intMgmt              active   yes"
        echo "intData              active   yes"
        exit 0
        ;;
    nodedev-list)
        echo "pci_0000_00_00_0"
        echo "pci_0000_01_10_0"
        exit 0
        ;;
    autostart)
        exit 0
        ;;
    define)
        exit 0
        ;;
    start)
        exit 0
        ;;
    list)
        exit 0
        ;;
    *)
        exit 1
        ;;
esac
MOCK_EOF
    chmod +x "${MOCKS_DIR}/virsh"
}

mock_xmllint() {
    cat > "${MOCKS_DIR}/xmllint" << 'MOCK_EOF'
#!/bin/bash
case "$1" in
    --xpath)
        # Simple mock - return a placeholder value
        echo "test-value"
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
MOCK_EOF
    chmod +x "${MOCKS_DIR}/xmllint"
}

# --- Test Execution ---------------------------------------------------------------

run_test() {
    local test_name="$1"
    local test_func="$2"
    
    echo -e "${BOLD}  $test_name${NC}"
    init_test "$test_name"
    
    if $test_func; then
        echo -e "  ${GREEN}[PASS]${NC}\n"
    else
        echo -e "  ${RED}[FAIL]${NC}\n"
    fi
    
    cleanup_test
}

# --- Test Summary ---------------------------------------------------------------

print_test_summary() {
    local total=$((TESTS_PASSED + TESTS_FAILED + TESTS_SKIPPED))
    echo ""
    echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
    echo -e "${BOLD}Test Summary${NC}"
    echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
    echo -e "  ${GREEN}Passed:${NC}  $TESTS_PASSED"
    echo -e "  ${RED}Failed:${NC}  $TESTS_FAILED"
    echo -e "  ${YELLOW}Skipped:${NC} $TESTS_SKIPPED"
    echo -e "  ${BOLD}Total:${NC}   $total"
    echo -e "${BOLD}═══════════════════════════════════════════════════════${NC}"
    echo ""
    
    if [ $TESTS_FAILED -gt 0 ]; then
        return 1
    fi
    return 0
}

export -f init_test cleanup_test assert_exit_code assert_file_exists assert_file_contains
export -f assert_command_success assert_command_fails assert_equals assert_not_equals
export -f assert_pass assert_fail skip_test create_fixture_xml create_fixture_invalid_xml
export -f mock_command mock_command_output mock_nmcli mock_ip mock_virsh mock_xmllint
export -f run_test print_test_summary
