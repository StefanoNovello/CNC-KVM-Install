#!/bin/bash
# =============================================================================
# Unit Tests: cnc_cluster_xml_helper.py
# =============================================================================

_TEST_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
source "$_TEST_DIR/helpers.sh"

SCRIPT_UNDER_TEST="$SCRIPTS_DIR/cnc_cluster_xml_helper.py"

# --- Helpers -----------------------------------------------------------------

get_prop_value() {
    local xml_file="$1"
    local key="$2"

    python3 - "$xml_file" "$key" << 'PYEOF'
import sys
import xml.etree.ElementTree as ET

xml_file, wanted = sys.argv[1], sys.argv[2]
tree = ET.parse(xml_file)
root = tree.getroot()

for e in root.iter():
    tag = e.tag.rsplit('}', 1)[-1]
    if tag != 'Property':
        continue

    k = None
    v = None
    for ak, av in e.attrib.items():
        l = ak.rsplit('}', 1)[-1]
        if l == 'key':
            k = av
        elif l == 'value':
            v = av

    if k == wanted:
        print(v or "")
        sys.exit(0)

print("")
PYEOF
}

create_cluster_fixture_ipv4() {
    local xml_file="$1"
    cat > "$xml_file" << 'XMLEOF'
<?xml version="1.0" encoding="UTF-8"?>
<Environment xmlns="http://schemas.dmtf.org/ovf/environment/1" xmlns:oe="http://schemas.dmtf.org/ovf/environment/1">
  <PropertySection>
    <Property oe:key="Deployment" oe:value="cnc_ipv4"/>
    <Property oe:key="VMName" oe:value="cnc-node"/>
    <Property oe:key="VMType" oe:value="Hybrid"/>
        <Property oe:key="IsSeed" oe:value="True"/>
    <Property oe:key="ManagementIPv4Address" oe:value="10.1.10.11"/>
    <Property oe:key="DataIPv4Address" oe:value="10.1.20.11"/>
        <Property oe:key="ManagementVIP" oe:value="10.1.10.200"/>
        <Property oe:key="DataVIP" oe:value="10.1.20.200"/>
        <Property oe:key="ManagementVIPName" oe:value="mgmt-vip.cnc.lab"/>
        <Property oe:key="DataVIPName" oe:value="data-vip.cnc.lab"/>
    <Property oe:key="ManagementIPv6Address" oe:value="::0"/>
    <Property oe:key="DataIPv6Address" oe:value="::0"/>
  </PropertySection>
</Environment>
XMLEOF
}

create_cluster_fixture_dual() {
    local xml_file="$1"
    cat > "$xml_file" << 'XMLEOF'
<?xml version="1.0" encoding="UTF-8"?>
<Environment xmlns="http://schemas.dmtf.org/ovf/environment/1" xmlns:oe="http://schemas.dmtf.org/ovf/environment/1">
  <PropertySection>
    <Property oe:key="Deployment" oe:value="cnc_dual"/>
    <Property oe:key="VMName" oe:value="dual-node"/>
    <Property oe:key="VMType" oe:value="Hybrid"/>
        <Property oe:key="IsSeed" oe:value="True"/>
    <Property oe:key="ManagementIPv4Address" oe:value="10.2.10.41"/>
    <Property oe:key="DataIPv4Address" oe:value="10.2.20.41"/>
        <Property oe:key="ManagementVIP" oe:value="10.2.10.200"/>
        <Property oe:key="DataVIP" oe:value="10.2.20.200"/>
        <Property oe:key="ManagementVIPName" oe:value="mgmt-vip.dual.lab"/>
        <Property oe:key="DataVIPName" oe:value="data-vip.dual.lab"/>
    <Property oe:key="ManagementIPv6Address" oe:value="2001:db8::41"/>
    <Property oe:key="DataIPv6Address" oe:value="2001:db8:1::41"/>
  </PropertySection>
</Environment>
XMLEOF
}

create_cluster_fixture_placeholder_vmname() {
        local xml_file="$1"
        cat > "$xml_file" << 'XMLEOF'
<?xml version="1.0" encoding="UTF-8"?>
<Environment xmlns="http://schemas.dmtf.org/ovf/environment/1" xmlns:oe="http://schemas.dmtf.org/ovf/environment/1">
    <PropertySection>
        <Property oe:key="Deployment" oe:value="cnc_ipv4"/>
        <Property oe:key="VMName" oe:value="REQUIRED:vm-hostname"/>
        <Property oe:key="VMType" oe:value="Hybrid"/>
        <Property oe:key="IsSeed" oe:value="True"/>
        <Property oe:key="ManagementIPv4Address" oe:value="10.9.10.11"/>
        <Property oe:key="DataIPv4Address" oe:value="10.9.20.11"/>
        <Property oe:key="ManagementVIP" oe:value="10.9.10.200"/>
        <Property oe:key="DataVIP" oe:value="10.9.20.200"/>
        <Property oe:key="ManagementVIPName" oe:value="mgmt-vip.placeholder.lab"/>
        <Property oe:key="DataVIPName" oe:value="data-vip.placeholder.lab"/>
        <Property oe:key="ManagementIPv6Address" oe:value="::0"/>
        <Property oe:key="DataIPv6Address" oe:value="::0"/>
    </PropertySection>
</Environment>
XMLEOF
}

# --- Tests -------------------------------------------------------------------

test_cluster_helper_generates_roles_and_ipv4() {
    command -v python3 >/dev/null 2>&1 || {
        skip_test "python3 not available"
        return 0
    }

    local in_xml="$TEST_TMPDIR/node1.xml"
    local out_dir="$TEST_TMPDIR/out"

    create_cluster_fixture_ipv4 "$in_xml"

    python3 "$SCRIPT_UNDER_TEST" --input "$in_xml" --nodes 5 --output-dir "$out_dir" >/dev/null 2>&1
    local rc=$?

    assert_exit_code 0 "$rc" "Cluster helper generates nodes 1..5"
    assert_file_exists "$out_dir/node1-node1.xml" "Node1 XML exists"
    assert_file_exists "$out_dir/node1-node2.xml" "Node2 XML exists"
    assert_file_exists "$out_dir/node1-node3.xml" "Node3 XML exists"
    assert_file_exists "$out_dir/node1-node4.xml" "Node4 XML exists"
    assert_file_exists "$out_dir/node1-node5.xml" "Node5 XML exists"

    local n1_seed n2_seed n2_mgmt n5_data n2_type n4_type n5_name n3_mgmt_name
    n1_seed=$(get_prop_value "$out_dir/node1-node1.xml" "IsSeed")
    n2_seed=$(get_prop_value "$out_dir/node1-node2.xml" "IsSeed")
    n2_mgmt=$(get_prop_value "$out_dir/node1-node2.xml" "ManagementIPv4Address")
    n5_data=$(get_prop_value "$out_dir/node1-node5.xml" "DataIPv4Address")
    n2_type=$(get_prop_value "$out_dir/node1-node2.xml" "VMType")
    n4_type=$(get_prop_value "$out_dir/node1-node4.xml" "VMType")
    n5_name=$(get_prop_value "$out_dir/node1-node5.xml" "VMName")
    n3_mgmt_name=$(get_prop_value "$out_dir/node1-node3.xml" "ManagementVIPName")

    assert_equals "True" "$n1_seed" "Node1 IsSeed is True"
    assert_equals "False" "$n2_seed" "Node2 IsSeed is False"
    assert_equals "10.1.10.12" "$n2_mgmt" "Node2 management IPv4 increments by +1"
    assert_equals "10.1.20.15" "$n5_data" "Node5 data IPv4 increments by +4"
    assert_equals "Hybrid" "$n2_type" "Node2 VMType is Hybrid"
    assert_equals "Worker" "$n4_type" "Node4 VMType is Worker"
    assert_equals "cnc-node-n5" "$n5_name" "Node5 VMName suffix applied"
    assert_equals "mgmt-vip.cnc.lab" "$n3_mgmt_name" "Management VIP DNS name remains identical across nodes"
}

test_cluster_helper_increments_ipv6_for_dual() {
    command -v python3 >/dev/null 2>&1 || {
        skip_test "python3 not available"
        return 0
    }

    local in_xml="$TEST_TMPDIR/node1_dual.xml"
    local out_dir="$TEST_TMPDIR/out_dual"

    create_cluster_fixture_dual "$in_xml"

    python3 "$SCRIPT_UNDER_TEST" --input "$in_xml" --nodes 3 --output-dir "$out_dir" >/dev/null 2>&1
    local rc=$?

    assert_exit_code 0 "$rc" "Dual-stack input generates cluster files"
    assert_file_exists "$out_dir/node1_dual-node2.xml" "Dual node2 XML exists"

    local n2_mgmt6 n3_data6
    n2_mgmt6=$(get_prop_value "$out_dir/node1_dual-node2.xml" "ManagementIPv6Address")
    n3_data6=$(get_prop_value "$out_dir/node1_dual-node3.xml" "DataIPv6Address")

    assert_equals "2001:db8::42" "$n2_mgmt6" "Node2 management IPv6 increments"
    assert_equals "2001:db8:1::43" "$n3_data6" "Node3 data IPv6 increments"
}

test_cluster_helper_rejects_bad_deployment() {
    command -v python3 >/dev/null 2>&1 || {
        skip_test "python3 not available"
        return 0
    }

    local in_xml="$TEST_TMPDIR/bad_deployment.xml"
    local out_dir="$TEST_TMPDIR/out_bad"

    create_cluster_fixture_ipv4 "$in_xml"
    python3 - "$in_xml" << 'PYEOF'
import sys
from pathlib import Path

p = Path(sys.argv[1])
p.write_text(p.read_text(encoding="utf-8").replace("cnc_ipv4", "cw_ipv4"), encoding="utf-8")
PYEOF

    python3 "$SCRIPT_UNDER_TEST" --input "$in_xml" --nodes 3 --output-dir "$out_dir" >/dev/null 2>&1
    local rc=$?

    assert_not_equals "0" "$rc" "Invalid deployment value is rejected"
}

test_cluster_helper_rejects_vip_equal_node_ip() {
    command -v python3 >/dev/null 2>&1 || {
        skip_test "python3 not available"
        return 0
    }

    local in_xml="$TEST_TMPDIR/vip_conflict.xml"
    local out_dir="$TEST_TMPDIR/out_vip_conflict"

    create_cluster_fixture_ipv4 "$in_xml"
    python3 - "$in_xml" << 'PYEOF'
import sys
from pathlib import Path

p = Path(sys.argv[1])
txt = p.read_text(encoding="utf-8")
txt = txt.replace('oe:key="ManagementVIP" oe:value="10.1.10.200"', 'oe:key="ManagementVIP" oe:value="10.1.10.12"')
p.write_text(txt, encoding="utf-8")
PYEOF

    # node2 ManagementIPv4Address will be 10.1.10.12, matching ManagementVIP.
    python3 "$SCRIPT_UNDER_TEST" --input "$in_xml" --nodes 3 --output-dir "$out_dir" >/dev/null 2>&1
    local rc=$?

    assert_not_equals "0" "$rc" "Helper rejects VIP equal to node interface IP"
}

test_cluster_helper_generates_vmname_from_placeholder() {
    command -v python3 >/dev/null 2>&1 || {
        skip_test "python3 not available"
        return 0
    }

    local in_xml="$TEST_TMPDIR/no_vmname.xml"
    local out_dir="$TEST_TMPDIR/out_no_vmname"

    create_cluster_fixture_placeholder_vmname "$in_xml"

    python3 "$SCRIPT_UNDER_TEST" --input "$in_xml" --nodes 2 --output-dir "$out_dir" >/dev/null 2>&1
    local rc=$?

    assert_exit_code 0 "$rc" "Helper works when VMName is placeholder"
    local n2_name
    n2_name=$(get_prop_value "$out_dir/no_vmname-node2.xml" "VMName")
    assert_equals "no_vmname-vm-n2" "$n2_name" "Placeholder VMName gets generated unique base"
}

test_cluster_helper_defaults_input_and_output_dir() {
    command -v python3 >/dev/null 2>&1 || {
        skip_test "python3 not available"
        return 0
    }

    local run_dir="$TEST_TMPDIR/default_paths"
    mkdir -p "$run_dir"
    create_cluster_fixture_ipv4 "$run_dir/ovf-env.xml"

    local output
    output=$(cd "$run_dir" && python3 "$SCRIPT_UNDER_TEST" --nodes 2 2>&1)
    local rc=$?

    assert_exit_code 0 "$rc" "Helper works with omitted --input"
    assert_file_exists "$run_dir/cluster_xmls/ovf-env-node1.xml" "Default output dir cluster_xmls contains node1"
    assert_file_exists "$run_dir/cluster_xmls/ovf-env-node2.xml" "Default output dir cluster_xmls contains node2"

    if echo "$output" | grep -q "Deployment mode:"; then
        assert_pass "Helper reports deployment mode"
    else
        assert_fail "Helper did not print expected run summary"
    fi
}

test_cluster_helper_help_includes_new_behavior() {
    command -v python3 >/dev/null 2>&1 || {
        skip_test "python3 not available"
        return 0
    }

    local help
    help=$(python3 "$SCRIPT_UNDER_TEST" --help 2>&1)
    local rc=$?

    assert_exit_code 0 "$rc" "--help exits successfully"
    if echo "$help" | grep -q "IsSeed=True for node1 and IsSeed=False"; then
        assert_pass "Help documents IsSeed behavior"
    else
        assert_fail "Help missing IsSeed behavior"
    fi
    if echo "$help" | grep -q "default: ./ovf-env.xml"; then
        assert_pass "Help documents default input"
    else
        assert_fail "Help missing default input"
    fi
    if echo "$help" | grep -q "default: ./cluster_xmls"; then
        assert_pass "Help documents default output directory"
    else
        assert_fail "Help missing default output directory"
    fi
}

# --- Run all -----------------------------------------------------------------

echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}${CYAN}cnc_cluster_xml_helper.py Unit Tests${NC}"
echo -e "${BOLD}${CYAN}═══════════════════════════════════════════════════════${NC}"
echo ""

run_test "Cluster Helper Generates Roles And IPv4" test_cluster_helper_generates_roles_and_ipv4
run_test "Cluster Helper Increments IPv6 For Dual" test_cluster_helper_increments_ipv6_for_dual
run_test "Cluster Helper Rejects Bad Deployment" test_cluster_helper_rejects_bad_deployment
run_test "Cluster Helper Rejects VIP Equals Node IP" test_cluster_helper_rejects_vip_equal_node_ip
run_test "Cluster Helper Generates VMName From Placeholder" test_cluster_helper_generates_vmname_from_placeholder
run_test "Cluster Helper Defaults Input And Output Dir" test_cluster_helper_defaults_input_and_output_dir
run_test "Cluster Helper Help Includes New Behavior" test_cluster_helper_help_includes_new_behavior

print_test_summary
