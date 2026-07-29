#!/usr/bin/env python3
"""
cnc_cluster_xml_helper.py

Generate per-node ovf-env.xml files for CNC cluster deployments from a single
node-1 source XML, using only Python standard library.

Key behavior:
- Source XML is treated as node 1.
- Generates node XMLs (default: nodes 2..N).
- Increments per-node interface addresses.
- Sets VMType to Hybrid for nodes 1..3, Worker for nodes 4+.

No third-party packages required.
"""

from __future__ import annotations

import argparse
import copy
import ipaddress
import sys
from pathlib import Path
import xml.etree.ElementTree as ET

OVF_ENV_NS = "http://schemas.dmtf.org/ovf/environment/1"

# Namespace-qualified attribute keys commonly used in ovf-env.xml
OE_KEY_ATTR = f"{{{OVF_ENV_NS}}}key"
OE_VALUE_ATTR = f"{{{OVF_ENV_NS}}}value"

DISABLED_IPV6_VALUES = {"::0", "0:0:0:0:0:0:0:0"}


class ClusterXmlError(Exception):
    """Raised for invalid input XML or unsupported generation scenarios."""


def local_name(tag: str) -> str:
    if "}" in tag:
        return tag.rsplit("}", 1)[1]
    return tag


def is_placeholder_value(value: str) -> bool:
    return value.strip().startswith("REQUIRED:")


def read_xml(path: Path) -> ET.ElementTree:
    try:
        return ET.parse(path)
    except ET.ParseError as exc:
        raise ClusterXmlError(f"XML parse error in {path}: {exc}") from exc


def index_properties(root: ET.Element) -> dict[str, ET.Element]:
    props: dict[str, ET.Element] = {}
    for elem in root.iter():
        if local_name(elem.tag) != "Property":
            continue

        key = (
            elem.attrib.get(OE_KEY_ATTR)
            or elem.attrib.get("oe:key")
            or elem.attrib.get("key")
        )
        if key:
            props[key] = elem
    return props


def get_property_value(props: dict[str, ET.Element], key: str) -> str | None:
    elem = props.get(key)
    if elem is None:
        return None

    return (
        elem.attrib.get(OE_VALUE_ATTR)
        or elem.attrib.get("oe:value")
        or elem.attrib.get("value")
    )


def set_property_value(props: dict[str, ET.Element], key: str, value: str) -> None:
    elem = props.get(key)
    if elem is None:
        raise ClusterXmlError(f"Property '{key}' not found in source XML")

    if OE_VALUE_ATTR in elem.attrib:
        elem.attrib[OE_VALUE_ATTR] = value
    elif "oe:value" in elem.attrib:
        elem.attrib["oe:value"] = value
    elif "value" in elem.attrib:
        elem.attrib["value"] = value
    else:
        # Most CNC files use oe:value; if absent, use a neutral namespaced attr.
        elem.attrib[OE_VALUE_ATTR] = value


def parse_deployment(props: dict[str, ET.Element]) -> tuple[bool, bool, str]:
    deployment = get_property_value(props, "Deployment") or ""

    if deployment == "cnc_ipv4":
        return True, False, deployment
    if deployment == "cnc_ipv6":
        return False, True, deployment
    if deployment == "cnc_dual":
        return True, True, deployment

    raise ClusterXmlError(
        "Deployment must be one of: cnc_ipv4, cnc_ipv6, cnc_dual "
        f"(found: '{deployment or '<empty>'}')"
    )


def validate_source_node_role(props: dict[str, ET.Element]) -> None:
    vm_type = get_property_value(props, "VMType")
    if vm_type and vm_type != "Hybrid":
        raise ClusterXmlError(
            "Source XML appears to be node 1 but VMType is not Hybrid. "
            "Node 1 must be Hybrid for cluster generation."
        )


def increment_ip(value: str, offset: int, family: int, field_name: str) -> str:
    if is_placeholder_value(value):
        raise ClusterXmlError(
            f"{field_name} has placeholder value '{value}'. Fill node-1 XML first."
        )

    if family == 6 and value.lower() in DISABLED_IPV6_VALUES:
        raise ClusterXmlError(
            f"{field_name} is '{value}', but deployment requires active IPv6 addresses."
        )

    try:
        ip = ipaddress.ip_address(value)
    except ValueError as exc:
        raise ClusterXmlError(f"{field_name} is not a valid IP address: '{value}'") from exc

    if ip.version != family:
        raise ClusterXmlError(
            f"{field_name} must be IPv{family}, but found IPv{ip.version}: '{value}'"
        )

    try:
        return str(ip + offset)
    except ValueError as exc:
        raise ClusterXmlError(
            f"{field_name} cannot be incremented by {offset} from '{value}'"
        ) from exc


def update_node_properties(
    root: ET.Element,
    node_index: int,
    base_vmname: str,
    require_ipv4: bool,
    require_ipv6: bool,
) -> None:
    props = index_properties(root)

    # Role rule: first 3 are Hybrid, rest are Worker.
    vm_type = "Hybrid" if node_index <= 3 else "Worker"
    set_property_value(props, "VMType", vm_type)

    # Ensure deterministic and unique VM names for generated nodes.
    set_property_value(props, "VMName", f"{base_vmname}-n{node_index}")

    # Seed rule: first node is seed, remaining nodes are non-seed.
    set_property_value(props, "IsSeed", "True" if node_index == 1 else "False")

    offset = node_index - 1

    if require_ipv4:
        for field in ("ManagementIPv4Address", "DataIPv4Address"):
            value = get_property_value(props, field)
            if not value:
                raise ClusterXmlError(f"{field} is missing/empty for deployment mode")
            set_property_value(props, field, increment_ip(value, offset, 4, field))

    if require_ipv6:
        for field in ("ManagementIPv6Address", "DataIPv6Address"):
            value = get_property_value(props, field)
            if not value:
                raise ClusterXmlError(f"{field} is missing/empty for deployment mode")
            set_property_value(props, field, increment_ip(value, offset, 6, field))

    validate_vip_not_equal_node_ip(props, node_index=node_index, require_ipv4=require_ipv4)


def derive_base_vmname(props: dict[str, ET.Element], default_base: str) -> str:
    vmname = get_property_value(props, "VMName")
    if not vmname or is_placeholder_value(vmname):
        return default_base
    return vmname


def validate_vip_not_equal_node_ip(
    props: dict[str, ET.Element],
    node_index: int,
    require_ipv4: bool,
) -> None:
    if not require_ipv4:
        return

    for vip_key, ip_key in (
        ("ManagementVIP", "ManagementIPv4Address"),
        ("DataVIP", "DataIPv4Address"),
    ):
        vip = get_property_value(props, vip_key)
        node_ip = get_property_value(props, ip_key)

        if not vip:
            raise ClusterXmlError(
                f"{vip_key} is missing/empty for node {node_index} in IPv4-capable deployment"
            )
        if is_placeholder_value(vip):
            raise ClusterXmlError(
                f"{vip_key} has placeholder value '{vip}'. Fill node-1 XML first."
            )
        if not node_ip:
            raise ClusterXmlError(f"{ip_key} is missing/empty for node {node_index}")

        try:
            vip_ip = ipaddress.ip_address(vip)
            node_addr = ipaddress.ip_address(node_ip)
        except ValueError as exc:
            raise ClusterXmlError(
                f"Invalid IPv4 value in {vip_key} or {ip_key} for node {node_index}"
            ) from exc

        if vip_ip.version != 4 or node_addr.version != 4:
            raise ClusterXmlError(
                f"{vip_key} and {ip_key} must both be IPv4 for node {node_index}"
            )

        if vip_ip == node_addr:
            raise ClusterXmlError(
                f"{vip_key} must not equal {ip_key} for node {node_index} ({vip_ip})"
            )


def write_xml(tree: ET.ElementTree, output_path: Path) -> None:
    # Keep XML reasonably readable on modern Python versions.
    if hasattr(ET, "indent"):
        ET.indent(tree, space="  ")  # type: ignore[attr-defined]

    tree.write(output_path, encoding="utf-8", xml_declaration=True)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Generate cluster ovf-env.xml files from a single node-1 XML "
            "(Python stdlib only). "
            "Always generates node1..N. Node1-3 are Hybrid, node4+ are Worker. "
            "Sets IsSeed=True for node1 and IsSeed=False for all other nodes."
        )
    )
    parser.add_argument(
        "--input",
        default="ovf-env.xml",
        help="Path to node-1 ovf-env.xml (default: ./ovf-env.xml)",
    )
    parser.add_argument(
        "--nodes",
        required=True,
        type=int,
        help="Total number of cluster nodes (>= 2 unless --include-first is used)",
    )
    parser.add_argument(
        "--output-dir",
        default="cluster_xmls",
        help="Directory where generated XML files will be written (default: ./cluster_xmls)",
    )
    parser.add_argument(
        "--name-prefix",
        default=None,
        help="Output file prefix (default: input file stem)",
    )
    parser.add_argument(
        "--overwrite",
        action="store_true",
        help="Overwrite existing output files",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    input_path = Path(args.input)
    output_dir = Path(args.output_dir)

    if not input_path.is_file():
        print(f"ERROR: input file not found: {input_path}", file=sys.stderr)
        return 1

    if args.nodes < 1:
        print("ERROR: --nodes must be >= 1", file=sys.stderr)
        return 1

    try:
        tree = read_xml(input_path)
        root = tree.getroot()
        source_props = index_properties(root)

        require_ipv4, require_ipv6, deployment = parse_deployment(source_props)
        validate_source_node_role(source_props)
        default_vmname_base = f"{input_path.stem}-vm"
        base_vmname = derive_base_vmname(source_props, default_base=default_vmname_base)

        output_dir.mkdir(parents=True, exist_ok=True)

        prefix = args.name_prefix or input_path.stem
        created: list[Path] = []

        start_idx = 1
        for node_idx in range(start_idx, args.nodes + 1):
            node_root = copy.deepcopy(root)
            update_node_properties(
                node_root,
                node_idx,
                base_vmname,
                require_ipv4=require_ipv4,
                require_ipv6=require_ipv6,
            )

            out_file = output_dir / f"{prefix}-node{node_idx}.xml"
            if out_file.exists() and not args.overwrite:
                raise ClusterXmlError(
                    f"Output file exists (use --overwrite): {out_file}"
                )

            node_tree = ET.ElementTree(node_root)
            write_xml(node_tree, out_file)
            created.append(out_file)

        print(f"Deployment mode: {deployment}")
        print("Generated files:")
        for p in created:
            print(f"  - {p}")
        return 0

    except ClusterXmlError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
