# CNC Scripts Unit Test Suite

Comprehensive mock test environment and unit tests for all Cisco CNC installation scripts.

## Overview

This test suite provides:
- **Mock Environment**: Isolated testing with mocked system commands
- **Test Helpers**: Common assertion and setup functions
- **Unit Tests**: Full coverage of all CNC scripts
- **Test Reporting**: Detailed test results with timestamps

## Structure

```
/home/admin/tests/
├── helpers.sh                 # Common test utilities and helpers
├── mocks/                     # Mock implementations of system commands
├── fixtures/                  # Test data and XML fixtures
├── reports/                   # Test execution reports
├── run_all_tests.sh          # Master test runner
├── test_cnc_xml_tool.sh      # cnc_xml_tool.sh tests
├── test_cnc_cluster_xml_helper.sh # cnc_cluster_xml_helper.py tests
├── test_cnc_network.sh       # cnc_network.sh tests
├── test_cnc_network_setup.sh # cnc_network_setup.sh tests
├── test_cnc_precheck.sh      # cnc_precheck.sh tests
├── test_cnc_install_vm.sh    # cnc_install_vm.sh tests
└── test_cnc_switch_to_sriov.sh # cnc_switch_to_sriov.sh tests
```

## Quick Start

### Run All Tests

```bash
bash /home/admin/tests/run_all_tests.sh
```

### Run Individual Test Suite

```bash
bash /home/admin/tests/test_cnc_xml_tool.sh
bash /home/admin/tests/test_cnc_cluster_xml_helper.sh
bash /home/admin/tests/test_cnc_network.sh
bash /home/admin/tests/test_cnc_network_setup.sh
bash /home/admin/tests/test_cnc_precheck.sh
bash /home/admin/tests/test_cnc_install_vm.sh
bash /home/admin/tests/test_cnc_switch_to_sriov.sh
```

## Test Coverage

### cnc_xml_tool.sh

- ✓ XML generation with default templates
- ✓ XML validation against schema
- ✓ Invalid file handling
- ✓ Default file path behavior (`./ovf-env.xml`)
- ✓ Password validation regex fix (quote escaping)
- ✓ Generate and validate pipeline

### cnc_network_setup.sh

- ✓ Argument parsing (required/optional args)
- ✓ Domain default removal (no longer defaults to `cisco.com`)
- ✓ Domain marked as optional in help
- ✓ Log file uses fixed name (no timestamp)
- ✓ Run lifecycle markers (start/end logging)
- ✓ tmux as first execution gate
- ✓ SSH interface detection
- ✓ Mock nmcli integration

### cnc_cluster_xml_helper.py

- ✓ Generates node XMLs from node1..N (always includes node1)
- ✓ Increments IPv4 addresses per node index
- ✓ Increments IPv6 addresses for dual-stack deployment
- ✓ Enforces role split (first three Hybrid, rest Worker)
- ✓ Enforces `IsSeed=True` for node1 and `IsSeed=False` for node2+
- ✓ Rejects unsupported deployment values
- ✓ Generates unique VMName values per node
- ✓ Preserves VIP DNS names identically across all nodes
- ✓ Rejects VIP values that match node interface IPs
- ✓ Supports default input (`./ovf-env.xml`) and default output dir (`./cluster_xmls`)

#### Declarative topology usage examples

```bash
# Auto mode (existing behavior)
sudo /home/admin/cnc_network_setup.sh --bridge-topology auto

# Single bridge only (management)
sudo /home/admin/cnc_network_setup.sh --bridge-topology single

# Single NIC VLAN split:
# untagged traffic -> intMgmt, VLAN 120 -> intData
sudo /home/admin/cnc_network_setup.sh --bridge-topology vlan-split --data-vlan 120

# Dual bridge with explicit data interface (must exist)
sudo /home/admin/cnc_network_setup.sh --bridge-topology dual --data-intf enp6s0

# Dual bridge with explicit data interface allowed to be down
sudo /home/admin/cnc_network_setup.sh --bridge-topology dual --data-intf-any-state enp6s0
```

### cnc_network.sh

- ✓ No-arg host-aware example config generation
- ✓ Config-driven bridge dispatch into `cnc_network_setup.sh --force-bridge`
- ✓ Config-driven SR-IOV dispatch into `cnc_network_setup.sh`
- ✓ Wrapper usage and config loading flow

### cnc_precheck.sh

- ✓ Root/sudo requirement enforcement
- ✓ Log file uses fixed name (no timestamp)
- ✓ Run lifecycle markers (start/end logging)
- ✓ tmux help guidance (--tmux-help flag)
- ✓ Helper functions (log, record_error, banner, etc.)
- ✓ Check sections (CPU virt, KVM, libvirtd)
- ✓ Report generation
- ✓ IOMMU detection
- ✓ Reboot prompt logic

### cnc_install_vm.sh

- ✓ Argument parsing (required vs optional)
- ✓ SRIOV mode validation (requires PCI addresses)
- ✓ Log file uses fixed name (no timestamp)
- ✓ Run lifecycle markers (start/end logging)
- ✓ Helper functions defined
- ✓ VM configuration constants
- ✓ Bridge names match network setup script
- ✓ Disk sizes configured
- ✓ Usage function backslash escaping fix
- ✓ Report generation function
- ✓ Mode detection logic
- ✓ Main execution sequence

### cnc_switch_to_sriov.sh

- ✓ tmux enforcement before network disruption
- ✓ Cleanup of bridge and stray VF host connections
- ✓ Dedicated pure SR-IOV transition flow
- ✓ VM install PCI hint output

## Test Helpers API

### Assertions

```bash
assert_exit_code <expected> <actual> [message]
assert_file_exists <file> [message]
assert_file_contains <file> <pattern> [message]
assert_command_success <command> [message]
assert_command_fails <command> [message]
assert_equals <expected> <actual> [message]
assert_not_equals <val1> <val2> [message]
```

### Setup & Fixtures

```bash
init_test <test_name>              # Initialize test environment
cleanup_test                       # Clean up temp directories
create_fixture_xml <file>          # Create valid test XML
create_fixture_invalid_xml <file>  # Create invalid test XML
```

### Mocking

```bash
mock_command <cmd> [exit_code] [output]
mock_command_output <cmd> <output>
mock_nmcli                         # Mock nmcli command
mock_ip                            # Mock ip command
mock_virsh                         # Mock virsh command
mock_xmllint                       # Mock xmllint command
```

### Test Execution

```bash
run_test <test_name> <test_function>
print_test_summary
```

## Mock Environment

The mock system commands simulate realistic behavior without requiring root or actual system modifications:

- **nmcli**: Network manager CLI (bridge creation, connection management)
- **ip**: Network interface configuration
- **virsh**: Libvirt virtual machine management
- **xmllint**: XML parsing and validation
- **dnf**: Package manager (mocked for installation checks)

## Environment Variables

Tests set these automatically:

- `TEST_MODE=true` - Enables test-safe code paths in scripts
- `TEST_TMPDIR` - Isolated temporary directory for each test
- `PATH` - Prepended with mocks directory
- `VAR_LOG_DIR` - Points to test temp directory

## Test Results

Each test run generates a timestamped report in `/home/admin/tests/reports/`:

```
test_run_20260630_143022.txt
```

Reports include:
- Test suite results
- Pass/fail counts
- Individual assertion details
- Full log output

## Integration with CI/CD

Tests can be integrated into CI/CD pipelines:

```bash
# Exit code 0 = all tests passed
# Exit code 1 = any test failed
bash /home/admin/tests/run_all_tests.sh
exit_code=$?

# Parse results for reporting
if [ $exit_code -eq 0 ]; then
    echo "Tests PASSED"
else
    echo "Tests FAILED"
fi
```

## Extending Tests

To add new tests:

1. Create a test function in the relevant test file
2. Use assertion helpers to validate behavior
3. Call `run_test <name> <function>`
4. Test will be automatically included in suite

Example:

```bash
test_my_feature() {
    local result=$(some_command)
    assert_equals "expected" "$result" "My feature works"
}

run_test "My Feature" test_my_feature
```

## Known Limitations

- Tests don't actually execute full script flows (prevents system changes)
- Mock commands provide limited functionality (focus on interface testing)
- Some tests verify structure/presence rather than functionality
- Tests run as non-root (so root-only checks are tested for enforcement)

## Troubleshooting

**Tests hang:**
- Check for interactive prompts (ask_yes_no functions)
- Verify mocks are executable: `ls -la /home/admin/tests/mocks/`

**Mocks not found:**
- Ensure PATH includes mocks: `echo $PATH`
- Check mocks are executable

**Log permissions:**
- Some tests may fail if `/var/log` isn't writable
- Tests create `$TEST_TMPDIR/var/log` as fallback

## Contributing

To improve test coverage:
1. Identify untested code paths in CNC scripts
2. Create corresponding unit tests
3. Update this README with new test descriptions
4. Run full suite to verify: `bash /home/admin/tests/run_all_tests.sh`
