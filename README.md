# CNC Lab Automation Scripts (Rocky Linux)

## Important Notice

These scripts are **lab automation helpers** for Cisco Crosswork Network Controller (CNC) single-node KVM deployment.

- They are tested on **Rocky Linux**.
- CNC is officially supported on **RHEL**.
- Therefore, this repository is **not intended for production deployments**.
- Scripts are provided **as-is**, with no warranty.
- The official Cisco approach is still the documented/manual installation procedure (series of manual commands and checks).

This project is meant to reduce repetitive work and add guardrails in lab/staging environments.

---

## What this repository provides

A scripted workflow around five core tasks:

1. Host prechecks for virtualization prerequisites.
2. Network setup (prefer SR-IOV, fallback to bridge only when required).
3. `ovf-env.xml` generation/validation.
4. VM image preparation and VM creation.
5. Validation logs and summary reports.

Optional helper:

6. Cluster XML expansion from a single node-1 `ovf-env.xml`.

The scripts are verbose by design and generate logs under `/var/log`.

---

## Recommended workflow (SR-IOV first)

### 1) Run host prechecks

```bash
sudo ./cnc_precheck.sh
```

This validates CPU virtualization, KVM/libvirt readiness, package/tooling, IOMMU/kernel parameters, and reboot requirements.

### 2) Generate and edit network configuration

```bash
./cnc_network.sh
# writes ./cnc_network.conf.example
```

Copy/edit to your active file (for example `cnc_network.conf`) and review values.

### 3) Apply network configuration

```bash
sudo ./cnc_network.sh ./cnc_network.conf
```

**Recommendation:** keep `MODE="sriov"` unless hardware constraints force bridge mode.

### 4) Generate and validate ovf-env.xml

Generate with network defaults from config:

```bash
./cnc_xml_tool.sh --generate --output ovf-env.xml --network-conf ./cnc_network.conf
```

Validate:

```bash
./cnc_xml_tool.sh --validate --xml ovf-env.xml --network-conf ./cnc_network.conf
```

Optional: generate cluster node XMLs from node-1 XML (Python stdlib only):

```bash
python3 ./cnc_cluster_xml_helper.py \
  --nodes 6 \
  --output-dir ./cluster_xmls
```

Notes:
- If `--input` is omitted, default input is `./ovf-env.xml`.
- Source XML is treated as node 1, and output always includes node1..N.
- Default output directory is `./cluster_xmls`.
- Node roles are enforced as: nodes 1-3 `Hybrid`, nodes 4+ `Worker`.
- `IsSeed` is enforced as `True` for node 1 and `False` for node 2+.
- `ManagementVIPName` and `DataVIPName` stay identical across all generated nodes.

### 5) Install the VM

```bash
sudo ./cnc_install_vm.sh \
  --tar /path/to/cnc-*.tar.gz \
  --xml ./ovf-env.xml \
  --vmname <vm-name> \
  --dir /opt/cnc/<vm-name> \
  --check-signature
```

`--check-signature` uses Cisco’s X.509 verification workflow when signature artifacts are present.

---

## Script reference and built-in checks

## `cnc_precheck.sh`

Purpose: validate host readiness before network/VM operations.

Built-in checks/features include:

- root/sudo enforcement.
- OS check (Rocky-targeted warning behavior).
- CPU virtualization flags (`vmx`/`svm`).
- KVM module checks.
- required package installation checks.
- libvirtd/service checks.
- IOMMU and boot-parameter guidance.
- `virt-host-validate` integration.
- reboot recommendation/reporting when required.
- detailed run lifecycle logging and report output.

## `cnc_network.sh` (configuration driver)

Purpose: configuration-file-driven network workflow.

Built-in checks/features include:

- no-arg mode generates a host-aware example config.
- loads/validates config keys and value formats.
- dispatches to network setup implementation with normalized args.
- validates SR-IOV capability before SR-IOV dispatch.
- supports bridge topology parameters when bridge mode is selected.

Use this as the preferred entry point for networking.

## `cnc_network_setup.sh`

Purpose: low-level network implementation (bridge or SR-IOV).

Built-in checks/features include:

- root/tooling preflight checks.
- mode resolution (auto/forced bridge/SR-IOV path).
- SSH session/interface safety checks before disruptive changes.
- bridge creation/validation path.
- SR-IOV VF configuration/validation path.
- libvirt visibility and DNS checks.
- run report and optional reboot prompt.

## `cnc_xml_tool.sh`

Purpose: generate and validate `ovf-env.xml` for single-node CNC.

Built-in checks/features include:

- generate template with required placeholders and defaults.
- validate XML structure and key property values.
- password policy checks.
- IPv4/netmask/gateway sanity checks.
- VIP checks and basic reachability checks.
- DNS/NTP checks.
- optional config-assisted behavior with `--network-conf`:
  - fills generated values from `cnc_network.conf`:
    - `MGMT_GW` -> `ManagementIPv4Gateway`
    - `MGMT_DNS` -> `DNSv4`
    - `MGMT_DOMAIN` -> `Domain`
  - validates that VM `ManagementIPv4Address` is inside `MGMT_IP` CIDR.
  - validates that VM `DataIPv4Address` is inside `DATA_IP` CIDR.

## `cnc_install_vm.sh`

Purpose: unpack image bundle, prepare disks/ISO, create VM.

Built-in checks/features include:

- root/tooling preflight checks.
- XML VM size extraction (`VMSize`) and profile mapping.
- forced ISO filename behavior (`ovf-env.xml` handling).
- extraction staging under tar filesystem with final move to install dir.
- optional second-stage archive extraction when signature workflow is present.
- optional signature verification (`--check-signature`) via Cisco verifier assets.
- qcow2 discovery and install-dir placement.
- extra disk creation.
- ownership normalization (`qemu:qemu`) for image directory.
- virt-install launch, validation, and run report.

## `cnc_cluster_xml_helper.py`

Purpose: create per-node cluster XML files from one node-1 `ovf-env.xml`.

Built-in behavior/features include:

- Python standard library only (no external packages).
- Deployment-aware address handling (`cnc_ipv4`, `cnc_ipv6`, `cnc_dual`).
- Per-node increment of interface addresses:
  - `ManagementIPv4Address`, `DataIPv4Address`
  - `ManagementIPv6Address`, `DataIPv6Address` (when required by deployment)
- Role enforcement by node index:
  - first 3 nodes -> `VMType=Hybrid`
  - remaining nodes -> `VMType=Worker`
- Seed enforcement by node index:
  - node 1 -> `IsSeed=True`
  - node 2+ -> `IsSeed=False`
- Deterministic and unique node naming via generated `VMName` suffix (`-n<index>`).
- If DNS VIP names are provided, values are preserved identically across nodes
  (no per-node suffixing).
- Safety check: `ManagementVIP` must not match `ManagementIPv4Address`, and
  `DataVIP` must not match `DataIPv4Address` for any generated node.

---

## Configuration-first networking model

Use `cnc_network.conf` as the source of truth for network values.

At minimum, keep these accurate:

- `MODE` (prefer `sriov`)
- `MGMT_INTF`, `MGMT_IP`, `MGMT_GW`, `MGMT_DNS`, `MGMT_DOMAIN`
- `DATA_INTF`, `DATA_IP` (and `DATA_GW` if required by your design)
- `NUM_VFS` for SR-IOV deployments

Then feed that same file into both network setup and XML validation/generation to keep host-level and VM-level values aligned.

---

## Testing

Unit tests live under `tests/`.

Run all:

```bash
bash tests/run_all_tests.sh
```

Run key suites individually:

```bash
bash tests/test_cnc_network.sh
bash tests/test_cnc_xml_tool.sh
bash tests/test_cnc_install_vm.sh
bash tests/test_cnc_precheck.sh
```

The test harness uses mocks to validate script logic safely.

---

## Logs and reports

Each major script writes:

- a main log (for example `/var/log/cnc_install.log`)
- a timestamped summary report (for example `/var/log/cnc_install_report_YYYYMMDD_HHMMSS.txt`)

Always review warnings, not only errors.

---

## Production guidance

For production CNC deployments:

- Use the officially supported platform and Cisco official installation method.
- Treat these scripts as reference automation for lab/staging acceleration.
- Validate every generated/applied value against your deployment standards.
