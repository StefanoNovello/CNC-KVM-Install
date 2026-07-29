#!/bin/bash
# =============================================================================
# CNC Scripts Unit Test Runner
# Orchestrates all test suites and generates comprehensive report
# =============================================================================

set -o pipefail

# --- Colors -------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# --- Configuration -----------------------------------------------------------
TEST_DIR=$(cd "$(dirname "$0")" && pwd)
SCRIPTS_DIR=$(cd "$(dirname "$0")/.." && pwd)
REPORT_DIR="$TEST_DIR/reports"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
REPORT_FILE="$REPORT_DIR/test_run_${TIMESTAMP}.txt"

# --- State -----------------------------------------------------------
TOTAL_PASSED=0
TOTAL_FAILED=0
TOTAL_SKIPPED=0
OVERALL_RC=0

# --- Functions -----------------------------------------------------------

run_test_suite() {
    local test_name="$1"
    local test_file="$2"
    
    echo ""
    echo -e "${BOLD}${YELLOW}Running: $test_name${NC}"
    echo "─────────────────────────────────────────────────────────────"
    
    if [ ! -f "$test_file" ]; then
        echo -e "${RED}ERROR: Test file not found: $test_file${NC}"
        return 1
    fi
    
    bash "$test_file" | tee -a "$REPORT_FILE"
    local rc=$?
    
    if [ $rc -ne 0 ]; then
        OVERALL_RC=1
    fi
    
    return $rc
}

print_header() {
    cat << 'HEADER' | tee "$REPORT_FILE"

╔════════════════════════════════════════════════════════════════════════════╗
║                                                                            ║
║            Cisco CNC Scripts - Comprehensive Unit Test Suite               ║
║                                                                            ║
╚════════════════════════════════════════════════════════════════════════════╝

HEADER
    
    echo "Timestamp: $(date)" | tee -a "$REPORT_FILE"
    echo "Test Directory: $TEST_DIR" | tee -a "$REPORT_FILE"
    echo "Report: $REPORT_FILE" | tee -a "$REPORT_FILE"
    echo "" | tee -a "$REPORT_FILE"
}

print_footer() {
    echo "" | tee -a "$REPORT_FILE"
    echo "╔════════════════════════════════════════════════════════════════════════════╗" | tee -a "$REPORT_FILE"
    echo "║ Test Run Complete                                                          ║" | tee -a "$REPORT_FILE"
    echo "╚════════════════════════════════════════════════════════════════════════════╝" | tee -a "$REPORT_FILE"
    echo "" | tee -a "$REPORT_FILE"
    echo "Exit Code: $OVERALL_RC" | tee -a "$REPORT_FILE"
    echo "" | tee -a "$REPORT_FILE"
}

# --- Main -----------------------------------------------------------

# Make sure report directory exists
mkdir -p "$REPORT_DIR"

# Print header
print_header

# Run all test suites
run_test_suite "cnc_xml_tool.sh"    "$TEST_DIR/test_cnc_xml_tool.sh"
run_test_suite "cnc_cluster_xml_helper.py" "$TEST_DIR/test_cnc_cluster_xml_helper.sh"
run_test_suite "cnc_network"        "$TEST_DIR/test_cnc_network.sh"
run_test_suite "cnc_precheck.sh"    "$TEST_DIR/test_cnc_precheck.sh"
run_test_suite "cnc_install_vm.sh"  "$TEST_DIR/test_cnc_install_vm.sh"

# Print footer
print_footer

echo ""
if [ $OVERALL_RC -eq 0 ]; then
    echo -e "${GREEN}${BOLD}All test suites completed successfully!${NC}"
    echo -e "${CYAN}Report: $REPORT_FILE${NC}"
else
    echo -e "${RED}${BOLD}Some tests failed. See report for details:${NC}"
    echo -e "${CYAN}$REPORT_FILE${NC}"
fi
echo ""

exit $OVERALL_RC
