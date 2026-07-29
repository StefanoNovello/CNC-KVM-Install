#!/bin/bash
# =============================================================================
# Cisco CNC ovf-env.xml Validator and Generator
# Target OS : Rocky Linux (RHEL-compatible)
# Version   : 1.0
# Date      : 2026-06-25
# Purpose   : Validate an existing ovf-env.xml against CNC single-VM
#             installation requirements, or generate a new template with
#             recommended defaults and clearly marked placeholders.
#
# Usage:
#   Validate an existing file:
#     ./cnc_xml_tool.sh --validate --xml ovf-env.xml
#
#   Generate a new template:
#     ./cnc_xml_tool.sh --generate --output /path/to/ovf-env.xml
#
#   Generate and immediately validate:
#     ./cnc_xml_tool.sh --generate --output ovf-env.xml --validate
# =============================================================================

# --- Log / report files ------------------------------------------------------
LOG_FILE="${LOG_FILE:-/var/log/cnc_xml_tool.log}"
REPORT_FILE="${REPORT_FILE:-/var/log/cnc_xml_tool_report_$(date +%Y%m%d_%H%M%S).txt}"

# --- Runtime state -----------------------------------------------------------
ERRORS=()
WARNINGS=()
INFO_ITEMS=()
MODE_VALIDATE=false
MODE_GENERATE=false
XML_FILE="./ovf-env.xml"
OUTPUT_FILE="./ovf-env.xml"
USE_NETWORK_CONF=false
NETWORK_CONF_FILE="./cnc_network.conf"
NETCFG_MGMT_GW=""
NETCFG_MGMT_DNS=""
NETCFG_MGMT_DOMAIN=""
NETCFG_MGMT_IP_CIDR=""
NETCFG_DATA_IP_CIDR=""
RUN_START_EPOCH=$(date +%s)
RUN_END_LOGGED=false

# --- Colour codes ------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# =============================================================================
# HELPERS
# =============================================================================

is_file_path_writable() {
    local path="$1"
    local dir

    [ "$path" = "/dev/null" ] && return 0

    dir=$(dirname "$path")
    [ -d "$dir" ] || mkdir -p "$dir" 2>/dev/null || return 1

    : >> "$path" 2>/dev/null
}

init_log_paths() {
    local requested_log_file="$LOG_FILE"
    local requested_report_file="$REPORT_FILE"

    if ! is_file_path_writable "$LOG_FILE"; then
        LOG_FILE="/dev/null"
        echo -e "  ${YELLOW}[WARN]${NC}  Cannot write log file ${requested_log_file}; logging redirected to /dev/null"
    fi

    if ! is_file_path_writable "$REPORT_FILE"; then
        REPORT_FILE="/dev/null"
        echo -e "  ${YELLOW}[WARN]${NC}  Cannot write report file ${requested_report_file}; report redirected to /dev/null"
    fi
}

log() {
    local level="$1"
    local msg="$2"
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    echo "${ts} [${level}] ${msg}" >> "$LOG_FILE"
    case "$level" in
        INFO)    echo -e "  ${GREEN}[INFO]${NC}  ${msg}" ;;
        WARN)    echo -e "  ${YELLOW}[WARN]${NC}  ${msg}" ;;
        ERROR)   echo -e "  ${RED}[ERROR]${NC} ${msg}" ;;
        SECTION) echo -e "\n${CYAN}${BOLD}>>> ${msg}${NC}" ;;
        STEP)    echo -e "\n${BOLD}--- ${msg}${NC}" ;;
    esac
}

log_run_start() {
    log INFO "========== RUN START (pid=$$, cwd=$(pwd), args: $*) =========="
}

log_run_end() {
    local rc="$1"
    [ "$RUN_END_LOGGED" = true ] && return
    RUN_END_LOGGED=true
    local duration=$(( $(date +%s) - RUN_START_EPOCH ))
    if [ "$rc" -eq 0 ]; then
        log INFO "========== RUN END (status=success, rc=${rc}, duration=${duration}s) =========="
    else
        log INFO "========== RUN END (status=aborted, rc=${rc}, duration=${duration}s) =========="
    fi
}

on_exit() {
    local rc=$?
    log_run_end "$rc"
}

trap on_exit EXIT

record_error()   { ERRORS+=("$1");    log ERROR "$1"; }
record_warning() { WARNINGS+=("$1");  log WARN  "$1"; }
record_info()    { INFO_ITEMS+=("$1"); log INFO  "$1"; }

banner() {
    local line="============================================================"
    echo -e "\n${BOLD}${line}${NC}"
    echo -e "${BOLD}  $1${NC}"
    echo -e "${BOLD}${line}${NC}"
    echo "$line"  >> "$LOG_FILE"
    echo "  $1"   >> "$LOG_FILE"
    echo "$line"  >> "$LOG_FILE"
}

fatal() {
    echo -e "${RED}${BOLD}  FATAL: $1${NC}"
    log ERROR "FATAL: $1"
    exit 1
}

# =============================================================================
# ARGUMENT PARSING
# =============================================================================

usage() {
    echo ""
    echo -e "${BOLD}Usage:${NC}"
    echo ""
    echo "  Validate an existing ovf-env.xml:"
    echo "    $0 --validate [--xml <path-to-ovf-env.xml>]"
    echo "    (default: ./ovf-env.xml)"
    echo ""
    echo "  Generate a new template:"
    echo "    $0 --generate [--output <path-to-ovf-env.xml>]"
    echo "    (default: ./ovf-env.xml)"
    echo ""
    echo "  Generate and then validate the new file:"
    echo "    $0 --generate [--output <path>] --validate"
    echo ""
    echo "  Use network config values (default path shown):"
    echo "    $0 --generate --output ovf-env.xml --network-conf [./cnc_network.conf]"
    echo ""
    exit 1
}

parse_args() {
    [ "$#" -lt 1 ] && usage
    while [[ "$#" -gt 0 ]]; do
        case "$1" in
            --validate) MODE_VALIDATE=true; shift ;;
            --generate) MODE_GENERATE=true; shift ;;
            --xml)      XML_FILE="$2";      shift 2 ;;
            --output)   OUTPUT_FILE="$2";   shift 2 ;;
            --network-conf)
                USE_NETWORK_CONF=true
                if [ -n "$2" ] && [[ "$2" != --* ]]; then
                    NETWORK_CONF_FILE="$2"
                    shift 2
                else
                    shift
                fi
                ;;
            --help|-h)  usage ;;
            *) echo -e "${RED}Unknown argument: $1${NC}"; usage ;;
        esac
    done

    if [ "$MODE_VALIDATE" = false ] && [ "$MODE_GENERATE" = false ]; then
        echo -e "${RED}ERROR: specify --validate and/or --generate${NC}"
        usage
    fi
    # When both flags set, validate the generated file
    if [ "$MODE_GENERATE" = true ] && [ "$MODE_VALIDATE" = true ]; then
        XML_FILE="$OUTPUT_FILE"
    fi
}

# =============================================================================
# XML EXTRACTION via xmllint + XPath
# Uses local-name() to avoid namespace declaration complexity
# =============================================================================

# Ensure xmllint is available
require_xmllint() {
    if ! command -v xmllint &>/dev/null; then
        log INFO "xmllint not found – installing libxml2..."
        dnf install -y libxml2 >> "$LOG_FILE" 2>&1
        command -v xmllint &>/dev/null || fatal "xmllint could not be installed"
    fi
}

# Extract a property value by oe:key using XPath local-name() predicate
# This avoids needing to register or strip namespaces
xml_get() {
    local xml_file="$1"
    local key="$2"

    # XPath: find any Property element whose attribute with local-name()='key'
    # equals the search key, then return the value of the attribute whose
    # local-name()='value'
    xmllint --xpath \
        "string(//*[local-name()='Property'][@*[local-name()='key']='${key}']/@*[local-name()='value'])" \
        "$xml_file" 2>/dev/null
}

# Extract a non-Property element by local-name (e.g. Kind, Version, Locale)
xml_get_element() {
    local xml_file="$1"
    local element="$2"
    xmllint --xpath \
        "string(//*[local-name()='${element}'])" \
        "$xml_file" 2>/dev/null
}

conf_get_value() {
    local conf_file="$1"
    local key="$2"
    local line value
    line=$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$conf_file" 2>/dev/null | tail -1)
    [ -n "$line" ] || return 1

    value="${line#*=}"
    value="$(echo "$value" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"

    if [[ "$value" == \"*\" ]]; then
        value="${value#\"}"
        value="${value%\"}"
    elif [[ "$value" == \'*\' ]]; then
        value="${value#\'}"
        value="${value%\'}"
    fi

    printf '%s' "$value"
    return 0
}

is_valid_cidr() {
    local cidr="$1"
    [[ "$cidr" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/([0-9]{1,2})$ ]] || return 1
    local ip="${cidr%/*}"
    local prefix="${cidr#*/}"
    is_valid_ipv4 "$ip" || return 1
    [ "$prefix" -ge 0 ] && [ "$prefix" -le 32 ]
}

ipv4_to_int() {
    local ip="$1"
    local o1 o2 o3 o4
    IFS='.' read -r o1 o2 o3 o4 <<< "$ip"
    echo $(( (o1 << 24) + (o2 << 16) + (o3 << 8) + o4 ))
}

cidr_contains_ip() {
    local cidr="$1"
    local ip="$2"
    is_valid_cidr "$cidr" || return 1
    is_valid_ipv4 "$ip" || return 1

    local net_ip prefix ip_int net_int mask
    net_ip="${cidr%/*}"
    prefix="${cidr#*/}"

    ip_int=$(ipv4_to_int "$ip")
    net_int=$(ipv4_to_int "$net_ip")

    if [ "$prefix" -eq 0 ]; then
        mask=0
    else
        mask=$(( (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF ))
    fi

    (( (ip_int & mask) == (net_int & mask) ))
}

load_network_conf_if_requested() {
    [ "$USE_NETWORK_CONF" = true ] || return 0

    [ -f "$NETWORK_CONF_FILE" ] || fatal "Network config file not found: ${NETWORK_CONF_FILE}"
    log SECTION "Loading network config: ${NETWORK_CONF_FILE}"

    NETCFG_MGMT_GW="$(conf_get_value "$NETWORK_CONF_FILE" "MGMT_GW" || true)"
    NETCFG_MGMT_DNS="$(conf_get_value "$NETWORK_CONF_FILE" "MGMT_DNS" || true)"
    NETCFG_MGMT_DOMAIN="$(conf_get_value "$NETWORK_CONF_FILE" "MGMT_DOMAIN" || true)"
    NETCFG_MGMT_IP_CIDR="$(conf_get_value "$NETWORK_CONF_FILE" "MGMT_IP" || true)"
    NETCFG_DATA_IP_CIDR="$(conf_get_value "$NETWORK_CONF_FILE" "DATA_IP" || true)"

    log INFO "Network conf values:"
    log INFO "  MGMT_GW=${NETCFG_MGMT_GW:-<empty>}"
    log INFO "  MGMT_DNS=${NETCFG_MGMT_DNS:-<empty>}"
    log INFO "  MGMT_DOMAIN=${NETCFG_MGMT_DOMAIN:-<empty>}"
    log INFO "  MGMT_IP=${NETCFG_MGMT_IP_CIDR:-<empty>}"
    log INFO "  DATA_IP=${NETCFG_DATA_IP_CIDR:-<empty>}"
}

# =============================================================================
# VALIDATION HELPERS
# =============================================================================

# Validate IPv4 address format
is_valid_ipv4() {
    local ip="$1"
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local IFS='.'
    read -ra octets <<< "$ip"
    for octet in "${octets[@]}"; do
        [ "$octet" -le 255 ] || return 1
    done
    return 0
}

is_placeholder_value() {
    local v="$1"
    [[ "$v" =~ ^REQUIRED: ]]
}

is_valid_ipv6() {
    local ip="$1"
    [ -n "$ip" ] || return 1
    [[ "$ip" == *:* ]] || return 1
    [[ "$ip" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
    [[ "$ip" != *:::* ]] || return 1
    return 0
}

is_valid_ipv6_prefix() {
    local p="$1"
    [[ "$p" =~ ^[0-9]+$ ]] || return 1
    [ "$p" -ge 0 ] && [ "$p" -le 128 ]
}

is_disabled_ipv6_value() {
    local v
    v=$(echo "$1" | tr '[:upper:]' '[:lower:]')
    [ "$v" = "::0" ] || [ "$v" = "0:0:0:0:0:0:0:0" ]
}

# Validate IPv4 netmask in dotted decimal
is_valid_netmask() {
    local mask="$1"
    # Must be a valid dotted-decimal netmask
    local valid_masks=(
        "255.255.255.255" "255.255.255.254" "255.255.255.252"
        "255.255.255.248" "255.255.255.240" "255.255.255.224"
        "255.255.255.192" "255.255.255.128" "255.255.255.0"
        "255.255.254.0"   "255.255.252.0"   "255.255.248.0"
        "255.255.240.0"   "255.255.224.0"   "255.255.192.0"
        "255.255.128.0"   "255.255.0.0"     "255.254.0.0"
        "255.252.0.0"     "255.248.0.0"     "255.240.0.0"
        "255.224.0.0"     "255.192.0.0"     "255.128.0.0"
        "255.0.0.0"       "254.0.0.0"       "252.0.0.0"
        "248.0.0.0"       "240.0.0.0"       "224.0.0.0"
        "192.0.0.0"       "128.0.0.0"       "0.0.0.0"
    )
    for m in "${valid_masks[@]}"; do
        [ "$mask" = "$m" ] && return 0
    done
    return 1
}

# Validate hostname / FQDN
is_valid_hostname() {
    local h="$1"
    [[ "$h" =~ ^[a-zA-Z0-9]([a-zA-Z0-9\-\.]{0,253}[a-zA-Z0-9])?$ ]]
}

# Check if two IPs are in the same /24 subnet (simple same-prefix check)
same_subnet_24() {
    local ip1="${1%.*}"
    local ip2="${2%.*}"
    [ "$ip1" = "$ip2" ]
}

# Ping test — 3 packets, 2 second timeout
ping_check() {
    local label="$1"
    local ip="$2"
    if ping -c 3 -W 2 "$ip" >> "$LOG_FILE" 2>&1; then
        record_info "${label} (${ip}) is reachable"
        return 0
    else
        record_warning "${label} (${ip}) did not respond to ping – verify reachability before install"
        return 1
    fi
}

# Password strength check matching Cisco requirements
check_password() {
    local pw="$1"
    local ok=true

    [ "${#pw}" -lt 8 ] && {
        record_error "CWPassword: must be at least 8 characters (currently ${#pw})"
        ok=false
    }
    [[ "$pw" =~ [A-Z] ]] || {
        record_error "CWPassword: must contain at least one uppercase letter"
        ok=false
    }
    [[ "$pw" =~ [a-z] ]] || {
        record_error "CWPassword: must contain at least one lowercase letter"
        ok=false
    }
    [[ "$pw" =~ [0-9] ]] || {
        record_error "CWPassword: must contain at least one number"
        ok=false
    }
    [[ "$pw" =~ [^a-zA-Z0-9] ]] || {
        record_error "CWPassword: must contain at least one special character"
        ok=false
    }
    local re_backslash='\\'
    local re_single="'"
    local re_double='"'
    local re_space=' '
    local forbidden_re="[${re_backslash}${re_single}${re_double}${re_space}]"
    [[ "$pw" =~ $forbidden_re ]] && {
        record_error "CWPassword: must not contain backslash, single quote, or double quote"
        ok=false
    }
    # Simple dictionary-word check
    local lower_pw
    lower_pw=$(echo "$pw" | tr '[:upper:]' '[:lower:]')
    local weak_patterns=("password" "cisco" "admin" "crosswork" "letmein" "welcome")
    for pattern in "${weak_patterns[@]}"; do
        if echo "$lower_pw" | grep -q "$pattern"; then
            record_warning "CWPassword: contains common word '${pattern}' – Cisco may reject this as a weak password"
        fi
    done

    [ "$ok" = true ]
}

# =============================================================================
# VALIDATION – MAIN
# =============================================================================

validate_xml() {
    banner "Validating ovf-env.xml: ${XML_FILE}"
    require_xmllint

    # -------------------------------------------------------------------------
    # 0. File and structure checks
    # -------------------------------------------------------------------------
    log SECTION "Structure and Well-Formedness"

    [ -f "$XML_FILE" ] || fatal "File not found: ${XML_FILE}"

    if xmllint --noout "$XML_FILE" >> "$LOG_FILE" 2>&1; then
        record_info "XML is well-formed"
    else
        fatal "XML is not well-formed. Fix syntax errors before proceeding."
    fi

    # Confirm root element is Environment
    local root
    root=$(xmllint --xpath "local-name(/*)" "$XML_FILE" 2>/dev/null)
    if [ "$root" = "Environment" ]; then
        record_info "Root element is <Environment> (correct)"
    else
        record_error "Root element is <${root}> – expected <Environment>"
    fi

    # Platform section
    local platform_kind
    platform_kind=$(xml_get_element "$XML_FILE" "Kind")
    local platform_ver
    platform_ver=$(xml_get_element "$XML_FILE" "Version")
    record_info "PlatformSection: Kind=${platform_kind:-<missing>} Version=${platform_ver:-<missing>}"
    [ -z "$platform_kind" ] && record_warning "PlatformSection/Kind is empty"
    [ -z "$platform_ver"  ] && record_warning "PlatformSection/Version is empty"

    # -------------------------------------------------------------------------
    # 1. Extract all relevant properties
    # -------------------------------------------------------------------------
    log SECTION "Extracting Properties"

    local CWPassword          ; CWPassword=$(          xml_get "$XML_FILE" "CWPassword")
    local CWUsername          ; CWUsername=$(          xml_get "$XML_FILE" "CWUsername")
    local VMSize              ; VMSize=$(              xml_get "$XML_FILE" "VMSize")
    local VMType              ; VMType=$(              xml_get "$XML_FILE" "VMType")
    local IsSeed              ; IsSeed=$(              xml_get "$XML_FILE" "IsSeed")
    local InitNodeCount       ; InitNodeCount=$(       xml_get "$XML_FILE" "InitNodeCount")
    local InitMasterCount     ; InitMasterCount=$(     xml_get "$XML_FILE" "InitMasterCount")
    local Deployment          ; Deployment=$(          xml_get "$XML_FILE" "Deployment")
    local Domain              ; Domain=$(              xml_get "$XML_FILE" "Domain")
    local Timezone            ; Timezone=$(            xml_get "$XML_FILE" "Timezone")
    local NTP                 ; NTP=$(                 xml_get "$XML_FILE" "NTP")
    local ThinProvisioned     ; ThinProvisioned=$(     xml_get "$XML_FILE" "ThinProvisioned")
    local EnableSkip          ; EnableSkip=$(          xml_get "$XML_FILE" "EnableSkipAutoInstallFeature")
    local EnforcePodRes       ; EnforcePodRes=$(       xml_get "$XML_FILE" "EnforcePodReservations")
    local IgnoreDiag          ; IgnoreDiag=$(          xml_get "$XML_FILE" "IgnoreDiagnosticsCheckFailure")
    local bckup_min_percent   ; bckup_min_percent=$(   xml_get "$XML_FILE" "bckup_min_percent")
    local logfs               ; logfs=$(               xml_get "$XML_FILE" "logfs")
    local ddatafs             ; ddatafs=$(             xml_get "$XML_FILE" "ddatafs")
    local ssd                 ; ssd=$(                 xml_get "$XML_FILE" "ssd")
    local ramdisk             ; ramdisk=$(             xml_get "$XML_FILE" "ramdisk")
    local K8sPodNet           ; K8sPodNet=$(           xml_get "$XML_FILE" "K8sPodNetworkV4")
    local K8sSvcNet           ; K8sSvcNet=$(           xml_get "$XML_FILE" "K8sServiceNetworkV4")
    local MgmtIP              ; MgmtIP=$(              xml_get "$XML_FILE" "ManagementIPv4Address")
    local MgmtMask            ; MgmtMask=$(            xml_get "$XML_FILE" "ManagementIPv4Netmask")
    local MgmtGW              ; MgmtGW=$(              xml_get "$XML_FILE" "ManagementIPv4Gateway")
    local MgmtVIP             ; MgmtVIP=$(             xml_get "$XML_FILE" "ManagementVIP")
    local MgmtVIPName         ; MgmtVIPName=$(         xml_get "$XML_FILE" "ManagementVIPName")
    local DataIP              ; DataIP=$(              xml_get "$XML_FILE" "DataIPv4Address")
    local DataMask            ; DataMask=$(            xml_get "$XML_FILE" "DataIPv4Netmask")
    local DataGW              ; DataGW=$(              xml_get "$XML_FILE" "DataIPv4Gateway")
    local DataVIP             ; DataVIP=$(             xml_get "$XML_FILE" "DataVIP")
    local DataVIPName         ; DataVIPName=$(         xml_get "$XML_FILE" "DataVIPName")
    local DNSv4               ; DNSv4=$(               xml_get "$XML_FILE" "DNSv4")
    local MgmtIPv6            ; MgmtIPv6=$(            xml_get "$XML_FILE" "ManagementIPv6Address")
    local MgmtIPv6GW          ; MgmtIPv6GW=$(          xml_get "$XML_FILE" "ManagementIPv6Gateway")
    local MgmtIPv6Mask        ; MgmtIPv6Mask=$(        xml_get "$XML_FILE" "ManagementIPv6Netmask")
    local DataIPv6            ; DataIPv6=$(            xml_get "$XML_FILE" "DataIPv6Address")
    local DataIPv6GW          ; DataIPv6GW=$(          xml_get "$XML_FILE" "DataIPv6Gateway")
    local DataIPv6Mask        ; DataIPv6Mask=$(        xml_get "$XML_FILE" "DataIPv6Netmask")
    local DNSv6               ; DNSv6=$(               xml_get "$XML_FILE" "DNSv6")

    # Log all extracted values
    log INFO "Extracted values:"
    for var in CWUsername VMSize VMType IsSeed InitNodeCount InitMasterCount \
               Deployment Domain Timezone NTP ThinProvisioned EnableSkip \
               EnforcePodRes IgnoreDiag bckup_min_percent logfs ddatafs ssd \
               ramdisk K8sPodNet K8sSvcNet MgmtIP MgmtMask MgmtGW MgmtVIP \
               MgmtVIPName DataIP DataMask DataGW DataVIP DataVIPName DNSv4 \
               MgmtIPv6 MgmtIPv6GW MgmtIPv6Mask DataIPv6 DataIPv6GW DataIPv6Mask DNSv6; do
        log INFO "  ${var} = ${!var:-<empty>}"
    done

    local deployment_requires_ipv4=false
    local deployment_requires_ipv6=false

    # -------------------------------------------------------------------------
    # 2. Mandatory field checks
    # -------------------------------------------------------------------------
    log SECTION "Mandatory Fields"

    # Password
    log STEP "CWPassword"
    if [ -z "$CWPassword" ] || [ "$CWPassword" = "**********" ]; then
        record_error "CWPassword is not set – this is required for VM login"
    else
        check_password "$CWPassword"
        record_info "CWPassword: set and passes format checks"
    fi

    # Username
    log STEP "CWUsername"
    if [ -z "$CWUsername" ]; then
        record_error "CWUsername is not set"
    else
        record_info "CWUsername: ${CWUsername}"
    fi

    # VMSize
    log STEP "VMSize"
    case "$VMSize" in
        XLarge|Large)
            record_info "VMSize: ${VMSize} (valid)" ;;
        "")
            record_error "VMSize is empty – must be 'XLarge' or 'Large'" ;;
        *)
            record_error "VMSize: '${VMSize}' is not valid – must be 'XLarge' or 'Large'" ;;
    esac

    # VMType / NodeType
    log STEP "VMType (NodeType)"
    if [ "$VMType" = "Hybrid" ]; then
        record_info "VMType: Hybrid (correct for single VM)"
    else
        record_error "VMType: '${VMType}' – must be 'Hybrid' for single VM install"
    fi

    # IsSeed
    log STEP "IsSeed"
    if [ "$IsSeed" = "True" ]; then
        record_info "IsSeed: True (correct)"
    else
        record_error "IsSeed: '${IsSeed}' – must be 'True' for single VM install"
    fi

    # InitNodeCount
    log STEP "InitNodeCount"
    if [ "$InitNodeCount" = "1" ]; then
        record_info "InitNodeCount: 1 (correct)"
    else
        record_error "InitNodeCount: '${InitNodeCount}' – must be '1' for single VM install"
    fi

    # InitMasterCount
    log STEP "InitMasterCount"
    if [ "$InitMasterCount" = "1" ]; then
        record_info "InitMasterCount: 1 (correct)"
    else
        record_error "InitMasterCount: '${InitMasterCount}' – must be '1' for single VM install"
    fi

    # EnableSkipAutoInstallFeature
    log STEP "EnableSkipAutoInstallFeature"
    if [ "$EnableSkip" = "True" ]; then
        record_info "EnableSkipAutoInstallFeature: True (required for single VM)"
    else
        record_error "EnableSkipAutoInstallFeature: '${EnableSkip}' – must be 'True' for single VM"
    fi

    # ThinProvisioned
    log STEP "ThinProvisioned"
    if [ "$ThinProvisioned" = "False" ]; then
        record_info "ThinProvisioned: False (correct for production)"
    elif [ "$ThinProvisioned" = "True" ]; then
        record_warning "ThinProvisioned: True – only acceptable for lab. Use False for production."
    else
        record_error "ThinProvisioned: '${ThinProvisioned}' – must be 'True' or 'False'"
    fi

    # EnforcePodReservations
    log STEP "EnforcePodReservations"
    if [ "$EnforcePodRes" = "True" ]; then
        record_info "EnforcePodReservations: True (correct)"
    elif [ "$EnforcePodRes" = "False" ]; then
        record_warning "EnforcePodReservations: False – only acceptable for lab"
    else
        record_error "EnforcePodReservations: '${EnforcePodRes}' – must be 'True' or 'False'"
    fi

    # IgnoreDiagnosticsCheckFailure
    log STEP "IgnoreDiagnosticsCheckFailure"
    case "$IgnoreDiag" in
        True)
            record_warning "IgnoreDiagnosticsCheckFailure: True – diagnostics ignored. Default (False) recommended for production." ;;
        False)
            record_info "IgnoreDiagnosticsCheckFailure: False (recommended default)" ;;
        "")
            record_warning "IgnoreDiagnosticsCheckFailure: empty – Cisco default is False" ;;
        *)
            record_error "IgnoreDiagnosticsCheckFailure: '${IgnoreDiag}' – must be 'True' or 'False'" ;;
    esac

    # Deployment
    log STEP "Deployment"
    case "$Deployment" in
        cnc_ipv4)
            deployment_requires_ipv4=true
            record_info "Deployment: cnc_ipv4 (IPv4-only deployment)" ;;
        cnc_ipv6)
            deployment_requires_ipv6=true
            record_info "Deployment: cnc_ipv6 (IPv6-only deployment)" ;;
        cnc_dual)
            deployment_requires_ipv4=true
            deployment_requires_ipv6=true
            record_info "Deployment: cnc_dual (dual-stack deployment)" ;;
        "")
            record_error "Deployment is empty – must be one of: cnc_ipv4, cnc_ipv6, cnc_dual" ;;
        *)
            record_error "Deployment: '${Deployment}' is not valid – must be one of: cnc_ipv4, cnc_ipv6, cnc_dual" ;;
    esac

    # -------------------------------------------------------------------------
    # 3. Network – Management
    # -------------------------------------------------------------------------
    log SECTION "Network – Management"

    log STEP "ManagementIPv4Address"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "ManagementIPv4Address not required for deployment '${Deployment}'"
    elif [ -z "$MgmtIP" ]; then
        record_error "ManagementIPv4Address is empty"
    elif is_valid_ipv4 "$MgmtIP"; then
        record_info "ManagementIPv4Address: ${MgmtIP} (valid IPv4)"
        if [ "$USE_NETWORK_CONF" = true ]; then
            if [ -z "$NETCFG_MGMT_IP_CIDR" ]; then
                record_warning "MGMT_IP missing in ${NETWORK_CONF_FILE}; cannot validate ManagementIPv4Address network membership"
            elif is_valid_cidr "$NETCFG_MGMT_IP_CIDR"; then
                if cidr_contains_ip "$NETCFG_MGMT_IP_CIDR" "$MgmtIP"; then
                    record_info "ManagementIPv4Address ${MgmtIP} is in MGMT_IP network ${NETCFG_MGMT_IP_CIDR}"
                else
                    record_error "ManagementIPv4Address ${MgmtIP} is not in MGMT_IP network ${NETCFG_MGMT_IP_CIDR}"
                fi
            else
                record_warning "MGMT_IP in ${NETWORK_CONF_FILE} is not a valid CIDR: ${NETCFG_MGMT_IP_CIDR}"
            fi
        fi
    else
        record_error "ManagementIPv4Address: '${MgmtIP}' is not a valid IPv4 address"
    fi

    log STEP "ManagementIPv4Netmask"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "ManagementIPv4Netmask not required for deployment '${Deployment}'"
    elif [ -z "$MgmtMask" ]; then
        record_error "ManagementIPv4Netmask is empty"
    elif is_valid_netmask "$MgmtMask"; then
        record_info "ManagementIPv4Netmask: ${MgmtMask} (valid)"
    else
        record_error "ManagementIPv4Netmask: '${MgmtMask}' is not a valid dotted-decimal netmask"
    fi

    log STEP "ManagementIPv4Gateway"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "ManagementIPv4Gateway not required for deployment '${Deployment}'"
    elif [ -z "$MgmtGW" ]; then
        record_error "ManagementIPv4Gateway is empty – install will fail without a reachable gateway"
    elif is_valid_ipv4 "$MgmtGW"; then
        record_info "ManagementIPv4Gateway: ${MgmtGW} (valid IPv4)"
        ping_check "Management gateway" "$MgmtGW"
    else
        record_error "ManagementIPv4Gateway: '${MgmtGW}' is not a valid IPv4 address"
    fi

    log STEP "ManagementVIP"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "ManagementVIP not required for deployment '${Deployment}'"
    elif [ -z "$MgmtVIP" ]; then
        record_error "ManagementVIP is empty"
    elif is_valid_ipv4 "$MgmtVIP"; then
        record_info "ManagementVIP: ${MgmtVIP} (valid IPv4)"
        # VIP and management IP should be in same subnet
        if [ -n "$MgmtIP" ] && is_valid_ipv4 "$MgmtIP"; then
            if same_subnet_24 "$MgmtIP" "$MgmtVIP"; then
                record_info "ManagementVIP and ManagementIPv4Address appear to be in the same /24"
            else
                record_warning "ManagementVIP ${MgmtVIP} and ManagementIPv4Address ${MgmtIP} are in different /24 subnets – verify this is intentional"
            fi
        fi
        # VIP should not already be in use
        if ping -c 1 -W 1 "$MgmtVIP" >> "$LOG_FILE" 2>&1; then
            record_warning "ManagementVIP ${MgmtVIP} is responding to ping – it may already be in use on the network"
        else
            record_info "ManagementVIP ${MgmtVIP} is not responding to ping (expected – VIP should be free)"
        fi
    else
        record_error "ManagementVIP: '${MgmtVIP}' is not a valid IPv4 address"
    fi

    # -------------------------------------------------------------------------
    # 4. Network – Data
    # -------------------------------------------------------------------------
    log SECTION "Network – Data"

    log STEP "DataIPv4Address"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "DataIPv4Address not required for deployment '${Deployment}'"
    elif [ -z "$DataIP" ]; then
        record_error "DataIPv4Address is empty"
    elif is_valid_ipv4 "$DataIP"; then
        record_info "DataIPv4Address: ${DataIP} (valid IPv4)"
        # Data IP should not be same as management IP
        [ "$DataIP" = "$MgmtIP" ] && \
            record_error "DataIPv4Address and ManagementIPv4Address are identical – they must be different"
        if [ "$USE_NETWORK_CONF" = true ]; then
            if [ -z "$NETCFG_DATA_IP_CIDR" ]; then
                record_warning "DATA_IP missing in ${NETWORK_CONF_FILE}; cannot validate DataIPv4Address network membership"
            elif is_valid_cidr "$NETCFG_DATA_IP_CIDR"; then
                if cidr_contains_ip "$NETCFG_DATA_IP_CIDR" "$DataIP"; then
                    record_info "DataIPv4Address ${DataIP} is in DATA_IP network ${NETCFG_DATA_IP_CIDR}"
                else
                    record_error "DataIPv4Address ${DataIP} is not in DATA_IP network ${NETCFG_DATA_IP_CIDR}"
                fi
            else
                record_warning "DATA_IP in ${NETWORK_CONF_FILE} is not a valid CIDR: ${NETCFG_DATA_IP_CIDR}"
            fi
        fi
    else
        record_error "DataIPv4Address: '${DataIP}' is not a valid IPv4 address"
    fi

    log STEP "DataIPv4Netmask"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "DataIPv4Netmask not required for deployment '${Deployment}'"
    elif [ -z "$DataMask" ]; then
        record_error "DataIPv4Netmask is empty"
    elif is_valid_netmask "$DataMask"; then
        record_info "DataIPv4Netmask: ${DataMask} (valid)"
    else
        record_error "DataIPv4Netmask: '${DataMask}' is not a valid dotted-decimal netmask"
    fi

    log STEP "DataIPv4Gateway"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "DataIPv4Gateway not required for deployment '${Deployment}'"
    elif [ -z "$DataGW" ]; then
        record_error "DataIPv4Gateway is empty – install will fail without a reachable gateway"
    elif is_valid_ipv4 "$DataGW"; then
        record_info "DataIPv4Gateway: ${DataGW} (valid IPv4)"
        ping_check "Data gateway" "$DataGW"
    else
        record_error "DataIPv4Gateway: '${DataGW}' is not a valid IPv4 address"
    fi

    log STEP "DataVIP"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "DataVIP not required for deployment '${Deployment}'"
    elif [ -z "$DataVIP" ]; then
        record_error "DataVIP is empty"
    elif is_valid_ipv4 "$DataVIP"; then
        record_info "DataVIP: ${DataVIP} (valid IPv4)"
        if ping -c 1 -W 1 "$DataVIP" >> "$LOG_FILE" 2>&1; then
            record_warning "DataVIP ${DataVIP} is responding to ping – may already be in use"
        else
            record_info "DataVIP ${DataVIP} is not responding to ping (expected)"
        fi
    else
        record_error "DataVIP: '${DataVIP}' is not a valid IPv4 address"
    fi

    # -------------------------------------------------------------------------
    # 5. Network – IPv6 (when required by deployment mode)
    # -------------------------------------------------------------------------
    log SECTION "Network – IPv6"

    log STEP "ManagementIPv6Address"
    if [ "$deployment_requires_ipv6" = false ]; then
        record_info "ManagementIPv6Address not required for deployment '${Deployment}'"
    elif [ -z "$MgmtIPv6" ] || is_placeholder_value "$MgmtIPv6" || is_disabled_ipv6_value "$MgmtIPv6"; then
        record_error "ManagementIPv6Address must be set for deployment '${Deployment}'"
    elif is_valid_ipv6 "$MgmtIPv6"; then
        record_info "ManagementIPv6Address: ${MgmtIPv6} (valid IPv6)"
    else
        record_error "ManagementIPv6Address: '${MgmtIPv6}' is not a valid IPv6 address"
    fi

    log STEP "ManagementIPv6Gateway"
    if [ "$deployment_requires_ipv6" = false ]; then
        record_info "ManagementIPv6Gateway not required for deployment '${Deployment}'"
    elif [ -z "$MgmtIPv6GW" ] || is_placeholder_value "$MgmtIPv6GW" || is_disabled_ipv6_value "$MgmtIPv6GW"; then
        record_error "ManagementIPv6Gateway must be set for deployment '${Deployment}'"
    elif is_valid_ipv6 "$MgmtIPv6GW"; then
        record_info "ManagementIPv6Gateway: ${MgmtIPv6GW} (valid IPv6)"
    else
        record_error "ManagementIPv6Gateway: '${MgmtIPv6GW}' is not a valid IPv6 address"
    fi

    log STEP "ManagementIPv6Netmask"
    if [ "$deployment_requires_ipv6" = false ]; then
        record_info "ManagementIPv6Netmask not required for deployment '${Deployment}'"
    elif [ -z "$MgmtIPv6Mask" ] || is_placeholder_value "$MgmtIPv6Mask"; then
        record_error "ManagementIPv6Netmask must be set for deployment '${Deployment}'"
    elif is_valid_ipv6_prefix "$MgmtIPv6Mask"; then
        record_info "ManagementIPv6Netmask: ${MgmtIPv6Mask} (valid prefix)"
    else
        record_error "ManagementIPv6Netmask: '${MgmtIPv6Mask}' is not a valid prefix (0-128)"
    fi

    log STEP "DataIPv6Address"
    if [ "$deployment_requires_ipv6" = false ]; then
        record_info "DataIPv6Address not required for deployment '${Deployment}'"
    elif [ -z "$DataIPv6" ] || is_placeholder_value "$DataIPv6" || is_disabled_ipv6_value "$DataIPv6"; then
        record_error "DataIPv6Address must be set for deployment '${Deployment}'"
    elif is_valid_ipv6 "$DataIPv6"; then
        record_info "DataIPv6Address: ${DataIPv6} (valid IPv6)"
    else
        record_error "DataIPv6Address: '${DataIPv6}' is not a valid IPv6 address"
    fi

    log STEP "DataIPv6Gateway"
    if [ "$deployment_requires_ipv6" = false ]; then
        record_info "DataIPv6Gateway not required for deployment '${Deployment}'"
    elif [ -z "$DataIPv6GW" ] || is_placeholder_value "$DataIPv6GW" || is_disabled_ipv6_value "$DataIPv6GW"; then
        record_error "DataIPv6Gateway must be set for deployment '${Deployment}'"
    elif is_valid_ipv6 "$DataIPv6GW"; then
        record_info "DataIPv6Gateway: ${DataIPv6GW} (valid IPv6)"
    else
        record_error "DataIPv6Gateway: '${DataIPv6GW}' is not a valid IPv6 address"
    fi

    log STEP "DataIPv6Netmask"
    if [ "$deployment_requires_ipv6" = false ]; then
        record_info "DataIPv6Netmask not required for deployment '${Deployment}'"
    elif [ -z "$DataIPv6Mask" ] || is_placeholder_value "$DataIPv6Mask"; then
        record_error "DataIPv6Netmask must be set for deployment '${Deployment}'"
    elif is_valid_ipv6_prefix "$DataIPv6Mask"; then
        record_info "DataIPv6Netmask: ${DataIPv6Mask} (valid prefix)"
    else
        record_error "DataIPv6Netmask: '${DataIPv6Mask}' is not a valid prefix (0-128)"
    fi

    # -------------------------------------------------------------------------
    # 6. DNS and NTP reachability
    # -------------------------------------------------------------------------
    log SECTION "DNS and NTP"

    log STEP "DNSv4"
    if [ "$deployment_requires_ipv4" = false ]; then
        record_info "DNSv4 not required for deployment '${Deployment}'"
    elif [ -z "$DNSv4" ]; then
        record_error "DNSv4 is empty – install will fail without a reachable DNS server"
    elif is_valid_ipv4 "$DNSv4"; then
        record_info "DNSv4: ${DNSv4} (valid IPv4)"
        ping_check "DNS server" "$DNSv4"
        # Test actual DNS resolution
        if nslookup cisco.com "$DNSv4" >> "$LOG_FILE" 2>&1; then
            record_info "DNS server ${DNSv4} resolves cisco.com successfully"
        else
            record_warning "DNS server ${DNSv4} could not resolve cisco.com – verify DNS is functional"
        fi
    else
        record_error "DNSv4: '${DNSv4}' is not a valid IPv4 address"
    fi

    log STEP "DNSv6"
    if [ "$deployment_requires_ipv6" = false ]; then
        record_info "DNSv6 not required for deployment '${Deployment}'"
    elif [ -z "$DNSv6" ] || is_placeholder_value "$DNSv6" || is_disabled_ipv6_value "$DNSv6"; then
        record_error "DNSv6 must be set for deployment '${Deployment}'"
    elif is_valid_ipv6 "$DNSv6"; then
        record_info "DNSv6: ${DNSv6} (valid IPv6)"
    else
        record_error "DNSv6: '${DNSv6}' is not a valid IPv6 address"
    fi

    log STEP "NTP"
    if [ -z "$NTP" ]; then
        record_error "NTP is empty – install will fail without a reachable NTP server"
    else
        record_info "NTP: ${NTP}"
        # NTP can be hostname or IP
        if is_valid_ipv4 "$NTP"; then
            ping_check "NTP server" "$NTP"
        else
            # Resolve the hostname first
            if host "$NTP" >> "$LOG_FILE" 2>&1; then
                record_info "NTP hostname ${NTP} resolves successfully"
            else
                record_warning "NTP hostname ${NTP} could not be resolved – check DNS and connectivity"
            fi
        fi
    fi

    # -------------------------------------------------------------------------
    # 7. Optional but reviewed fields
    # -------------------------------------------------------------------------
    log SECTION "Recommended and Optional Fields"

    log STEP "Domain"
    if [ -n "$Domain" ]; then
        is_valid_hostname "$Domain" \
            && record_info "Domain: ${Domain} (valid format)" \
            || record_warning "Domain: '${Domain}' does not look like a valid domain name"
    else
        record_warning "Domain is empty – optional but recommended"
    fi

    log STEP "Timezone"
    if [ -n "$Timezone" ]; then
        if timedatectl list-timezones 2>/dev/null | grep -qx "$Timezone"; then
            record_info "Timezone: ${Timezone} (valid IANA timezone)"
        else
            record_warning "Timezone: '${Timezone}' not found in timedatectl list-timezones – verify it is a valid IANA timezone"
        fi
    else
        record_warning "Timezone is empty – UTC will be used as default"
    fi

    log STEP "Disk sizes (logfs / ddatafs / ssd)"
    if [ -n "$logfs" ]; then
        if [[ "$logfs" =~ ^[0-9]+$ ]] && [ "$logfs" -ge 20 ] && [ "$logfs" -le 1000 ]; then
            record_info "logfs: ${logfs} GB (valid: range 20–1000)"
        else
            record_error "logfs: '${logfs}' is out of range – must be 20 to 1000 GB"
        fi
    else
        record_warning "logfs is empty – Cisco default (20 GB) will be used"
    fi

    if [ -n "$ddatafs" ]; then
        if [[ "$ddatafs" =~ ^[0-9]+$ ]] && [ "$ddatafs" -ge 485 ] && [ "$ddatafs" -le 8000 ]; then
            record_info "ddatafs: ${ddatafs} GB (valid: range 485–8000)"
        else
            record_error "ddatafs: '${ddatafs}' is out of range – must be 485 to 8000 GB"
        fi
    else
        record_warning "ddatafs is empty – Cisco default (485 GB) will be used"
    fi

    if [ -n "$ssd" ]; then
        if [[ "$ssd" =~ ^[0-9]+$ ]] && [ "$ssd" -ge 15 ]; then
            record_info "ssd: ${ssd} GB (valid)"
        else
            record_error "ssd: '${ssd}' – must be a number >= 15"
        fi
    fi

    log STEP "BackupMinPercent (bckup_min_percent)"
    if [ -n "$bckup_min_percent" ]; then
        if [[ "$bckup_min_percent" =~ ^[0-9]+$ ]] && \
           [ "$bckup_min_percent" -ge 1 ] && [ "$bckup_min_percent" -le 80 ]; then
            record_info "bckup_min_percent: ${bckup_min_percent} (valid: range 1–80)"
        else
            record_error "bckup_min_percent: '${bckup_min_percent}' – must be 1 to 80"
        fi
    else
        record_warning "bckup_min_percent is empty – Cisco default (35) will be used"
    fi

    log STEP "RamdiskSize (ramdisk)"
    if [ -n "$ramdisk" ] && [ "$ramdisk" != "0" ]; then
        if [[ "$ramdisk" =~ ^[0-9]+$ ]] && [ "$ramdisk" -lt 2 ]; then
            record_error "ramdisk: '${ramdisk}' – minimum value is 2 when non-zero"
        else
            record_warning "ramdisk: ${ramdisk} is set to a non-zero value – for lab/demo only. Do NOT use in production."
        fi
    else
        record_info "ramdisk: 0 (not using RAM disk – correct for production)"
    fi

    log STEP "K8s Networks"
    for k8s_var in K8sPodNet K8sSvcNet; do
        local val="${!k8s_var}"
        if [ -n "$val" ]; then
            is_valid_ipv4 "$val" \
                && record_info "${k8s_var}: ${val} (valid IPv4)" \
                || record_error "${k8s_var}: '${val}' is not a valid IPv4 address"
        else
            record_warning "${k8s_var} is empty – Cisco default will be used"
        fi
    done
}

# =============================================================================
# GENERATE – CREATE A FRESH TEMPLATE
# =============================================================================

generate_xml() {
    banner "Generating ovf-env.xml Template: ${OUTPUT_FILE}"

    local mgmt_gw_value="REQUIRED:x.x.x.x"
    local dnsv4_value="REQUIRED:x.x.x.x"
    local domain_value="REQUIRED:yourdomain.com"

    if [ "$USE_NETWORK_CONF" = true ]; then
        [ -n "$NETCFG_MGMT_GW" ] && mgmt_gw_value="$NETCFG_MGMT_GW"
        [ -n "$NETCFG_MGMT_DNS" ] && dnsv4_value="$NETCFG_MGMT_DNS"
        [ -n "$NETCFG_MGMT_DOMAIN" ] && domain_value="$NETCFG_MGMT_DOMAIN"
        record_info "Generation defaults loaded from ${NETWORK_CONF_FILE} where available"
    fi

    # Warn if file already exists
    if [ -f "$OUTPUT_FILE" ]; then
        echo -e "${YELLOW}  File already exists: ${OUTPUT_FILE}${NC}"
        read -rp "$(echo -e "${YELLOW}  Overwrite? [y/n]: ${NC}")" yn
        case "$yn" in
            [Yy]*) log INFO "Overwriting existing file." ;;
            *)     log INFO "Aborted by user."; exit 0 ;;
        esac
    fi

    # Ensure output directory exists
    local out_dir
    out_dir=$(dirname "$OUTPUT_FILE")
    mkdir -p "$out_dir" 2>/dev/null

    # Write the template
    # - REQUIRED fields that need user input have value="REQUIRED:<description>"
    # - Fields with safe defaults are pre-filled
    # - Optional fields have value="" with a comment
    cat > "$OUTPUT_FILE" << XMLEOF
<?xml version="1.0" encoding="UTF-8"?>
<!--
================================================================================
  Cisco Crosswork Network Controller – KVM Single VM Deployment Template
  ovf-env.xml

  INSTRUCTIONS:
    Replace all values marked REQUIRED:<description> with your actual values.
    Review all DEFAULT:<value> entries and change if needed.
    Do not rename this file – Cisco requires it to be named exactly ovf-env.xml.
    Command below is written oddly due to xml not allowing double dash incomments
    Validate this file with:  ./cnc_xml_tool.sh - -validate - -xml ovf-env.xml
================================================================================
-->
<Environment
     xmlns="http://schemas.dmtf.org/ovf/environment/1"
     xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
     xmlns:oe="http://schemas.dmtf.org/ovf/environment/1"
     xmlns:ve="http://www.vmware.com/schema/ovfenv"
     oe:id="">

   <PlatformSection>
      <Kind>KVM</Kind>
      <Version>7.2.0</Version>
      <Vendor>KVM</Vendor>
      <Locale>en</Locale>
   </PlatformSection>

   <PropertySection>

      <!-- ================================================================== -->
      <!-- CREDENTIALS                                                         -->
      <!-- ================================================================== -->

      <!-- VM login username. Default is cw-admin and should not be changed.  -->
      <Property oe:key="CWUsername"
                oe:value="cw-admin"/>

      <!-- VM login password.
           Requirements:
             - Minimum 8 characters
             - Must include uppercase, lowercase, numbers, special character
             - Must NOT contain: backslash, single quote, double quote
             - Must not resemble dictionary words                               -->
      <Property oe:key="CWPassword"
                oe:value="REQUIRED:StrongPassword-min8chars-upper+lower+number+special"/>

      <!-- ================================================================== -->
      <!-- VM IDENTITY                                                         -->
      <!-- ================================================================== -->

      <!-- VM hostname. Should match the - -vmname argument in cnc_install_vm.sh -->
      <Property oe:key="VMName"
                oe:value="REQUIRED:vm-hostname"/>

      <!-- VM size profile. Valid values: XLarge, Large                        -->
      <Property oe:key="VMSize"
                oe:value="XLarge"/>

      <!-- VM type. Must be Hybrid for single VM deployment.                   -->
      <Property oe:key="VMType"
                oe:value="Hybrid"/>

      <!-- VM location. Leave as default unless advised otherwise.             -->
      <Property oe:key="VMLocation"
                oe:value="default"/>

      <!-- ================================================================== -->
      <!-- SINGLE VM TOPOLOGY – DO NOT CHANGE THESE VALUES                    -->
      <!-- ================================================================== -->

      <!-- Must be True for single VM deployment.                              -->
      <Property oe:key="IsSeed"
                oe:value="True"/>

      <!-- Must be 1 for single VM deployment.                                 -->
      <Property oe:key="InitNodeCount"
                oe:value="1"/>

      <!-- Must be 1 for single VM deployment.                                 -->
      <Property oe:key="InitMasterCount"
                oe:value="1"/>

      <!-- Must be True for single VM deployment.                              -->
      <Property oe:key="EnableSkipAutoInstallFeature"
                oe:value="True"/>

      <!-- ================================================================== -->
      <!-- MANAGEMENT NETWORK                                                  -->
      <!-- ================================================================== -->

      <!-- Management IP address of the VM (IPv4, dotted decimal).            -->
      <Property oe:key="ManagementIPv4Address"
                oe:value="REQUIRED:x.x.x.x"/>

      <!-- Management subnet mask (dotted decimal, e.g. 255.255.255.0).       -->
      <Property oe:key="ManagementIPv4Netmask"
                oe:value="REQUIRED:255.255.255.0"/>

      <!-- Management default gateway. Must be reachable or install will fail. -->
      <Property oe:key="ManagementIPv4Gateway"
                oe:value="${mgmt_gw_value}"/>

      <!-- Management Virtual IP. Must be free (not in use) on the network.   -->
      <Property oe:key="ManagementVIP"
                oe:value="REQUIRED:x.x.x.x"/>

      <!-- Management VIP DNS name (optional). Leave empty if not using DNS.  -->
      <Property oe:key="ManagementVIPName"
                oe:value=""/>

      <!-- IPv6 management (set to ::0 if not using IPv6).                    -->
      <Property oe:key="ManagementIPv6Address"
                oe:value="::0"/>
      <Property oe:key="ManagementIPv6Gateway"
                oe:value="::1"/>
      <Property oe:key="ManagementIPv6Netmask"
                oe:value="112"/>

      <!-- ================================================================== -->
      <!-- DATA NETWORK                                                        -->
      <!-- ================================================================== -->

      <!-- Data plane IP address of the VM (IPv4, dotted decimal).            -->
      <Property oe:key="DataIPv4Address"
                oe:value="REQUIRED:x.x.x.x"/>

      <!-- Data plane subnet mask (dotted decimal).                            -->
      <Property oe:key="DataIPv4Netmask"
                oe:value="REQUIRED:255.255.255.0"/>

      <!-- Data plane gateway. Must be reachable or install will fail.        -->
      <Property oe:key="DataIPv4Gateway"
                oe:value="REQUIRED:x.x.x.x"/>

      <!-- Data Virtual IP. Must be free (not in use) on the network.         -->
      <Property oe:key="DataVIP"
                oe:value="REQUIRED:x.x.x.x"/>

      <!-- Data VIP DNS name (optional). Leave empty if not using DNS.        -->
      <Property oe:key="DataVIPName"
                oe:value=""/>

      <!-- IPv6 data (set to ::0 if not using IPv6).                          -->
      <Property oe:key="DataIPv6Address"
                oe:value="::0"/>
      <Property oe:key="DataIPv6Gateway"
                oe:value="::1"/>
      <Property oe:key="DataIPv6Netmask"
                oe:value="64"/>

      <!-- ================================================================== -->
      <!-- DNS AND NTP                                                         -->
      <!-- ================================================================== -->

      <!-- DNS server IPv4. Must be reachable or install will fail.           -->
      <Property oe:key="DNSv4"
                oe:value="${dnsv4_value}"/>

      <!-- DNS server IPv6 (set to ::0 if not using IPv6).                    -->
      <Property oe:key="DNSv6"
                oe:value="::0"/>

      <!-- NTP server hostname or IP. Must be reachable or install will fail. -->
      <Property oe:key="NTP"
                oe:value="REQUIRED:ntp-server-hostname-or-ip"/>

      <!-- ================================================================== -->
      <!-- DOMAIN AND LOCALE                                                   -->
      <!-- ================================================================== -->

      <!-- DNS search domain for the VM.                                       -->
      <Property oe:key="Domain"
                oe:value="${domain_value}"/>

      <!-- Timezone in IANA format (e.g. Europe/Berlin, America/New_York).    -->
      <!-- Full list: timedatectl list-timezones                              -->
      <Property oe:key="Timezone"
                oe:value="UTC"/>

      <!-- ================================================================== -->
      <!-- DEPLOYMENT MODE                                                     -->
      <!-- ================================================================== -->

    <!-- IP stack mode. Valid values:                                        -->
    <!--   - cnc_ipv4 : IPv4-only                                            -->
    <!--   - cnc_ipv6 : IPv6-only                                            -->
    <!--   - cnc_dual : dual-stack IPv4 + IPv6                               -->
      <Property oe:key="Deployment"
            oe:value="cnc_ipv4"/>

      <!-- Kubernetes pod network (default /16 CIDR).                         -->
      <Property oe:key="K8sPodNetworkV4"
                oe:value="10.244.0.0"/>

      <!-- Kubernetes service network (default /16 CIDR).                     -->
      <Property oe:key="K8sServiceNetworkV4"
                oe:value="10.96.0.0"/>

      <!-- ================================================================== -->
      <!-- RESOURCE AND STORAGE SETTINGS                                       -->
      <!-- ================================================================== -->

      <!-- Set to False for production. True only for lab.                    -->
      <Property oe:key="ThinProvisioned"
                oe:value="False"/>

      <!-- Log partition size in GB. Range: 20–1000. Default: 20.            -->
      <Property oe:key="logfs"
                oe:value="20"/>

      <!-- Data disk size in GB. Range: 485–8000. Default: 485.              -->
      <Property oe:key="ddatafs"
                oe:value="485"/>

      <!-- SSD/extra partition size in GB. Minimum: 15.                       -->
      <Property oe:key="ssd"
                oe:value="15"/>

      <!-- Core filesystem size. Default: 18. Do not change unless advised.  -->
      <Property oe:key="corefs"
                oe:value="18"/>

      <!-- RAM disk size. Set to 0 for production.                            -->
      <!-- WARNING: Non-zero value is for temporary lab/demo ONLY.           -->
      <!-- VM cannot recover after restart if ramdisk is non-zero.           -->
      <Property oe:key="ramdisk"
                oe:value="0"/>

      <!-- Minimum backup partition percentage. Range: 1–80. Default: 35.   -->
      <Property oe:key="bckup_min_percent"
                oe:value="35"/>

      <!-- ================================================================== -->
      <!-- INSTALLATION BEHAVIOUR                                             -->
      <!-- ================================================================== -->

      <!-- Enforces pod resource reservations. True recommended for production. -->
      <Property oe:key="EnforcePodReservations"
                oe:value="True"/>

      <!-- If True, installation continues even if diagnostics fail.          -->
      <!-- Recommended: False for production, True only if Cisco advises.    -->
      <Property oe:key="IgnoreDiagnosticsCheckFailure"
                oe:value="False"/>

      <!-- Hard CPU/memory reservations. True for production (recommended).   -->
      <Property oe:key="EnableHardReservations"
                oe:value="True"/>

      <!-- CwInstaller: leave as False unless using Docker installer tool.    -->
      <Property oe:key="CwInstaller"
                oe:value="False"/>

      <!-- UseNonDefaultCalicoBgpPort: leave as False unless advised.         -->
      <Property oe:key="UseNonDefaultCalicoBgpPort"
                oe:value="False"/>

      <!-- EFI Secure Boot. Set True if host firmware has Secure Boot enabled. -->
      <Property oe:key="bootOptions.efiSecureBootEnabled"
                oe:value="True"/>

      <!-- Disclaimer text. Leave as-is.                                       -->
      <Property oe:key="Disclaimer"
                oe:value="Cisco Crosswork"/>

      <!-- ================================================================== -->
      <!-- CLUSTER KEYS (leave empty for fresh install)                       -->
      <!-- ================================================================== -->

      <Property oe:key="ClusterCaKey"      oe:value=""/>
      <Property oe:key="ClusterCaPubKey"   oe:value=""/>
      <Property oe:key="K8Orch"            oe:value=""/>

   </PropertySection>
</Environment>
XMLEOF

    local rc=$?
    if [ $rc -eq 0 ] && [ -f "$OUTPUT_FILE" ]; then
        log INFO "Template generated: ${OUTPUT_FILE}"
        echo ""
        echo -e "${GREEN}${BOLD}  Template written to: ${OUTPUT_FILE}${NC}"
        echo ""
        echo -e "  ${BOLD}Next steps:${NC}"
        echo -e "  1. Open the file and replace all ${BOLD}REQUIRED:${NC} placeholders"
        echo -e "     with your actual values:"
        echo -e "     ${CYAN}grep -n 'REQUIRED' ${OUTPUT_FILE}${NC}"
        echo ""
        echo -e "  2. Validate the completed file:"
        echo -e "     ${CYAN}./cnc_xml_tool.sh --validate --xml ${OUTPUT_FILE}${NC}"
        echo ""
        echo -e "  3. Check how many REQUIRED placeholders remain:"
        echo -e "     ${CYAN}grep -c 'REQUIRED' ${OUTPUT_FILE}${NC}"
        echo ""

        # Show which fields still need filling
        local required_count
        required_count=$(grep -c 'REQUIRED' "$OUTPUT_FILE" 2>/dev/null || echo 0)
        echo -e "  ${YELLOW}${required_count} fields require your input:${NC}"
        grep -n 'REQUIRED' "$OUTPUT_FILE" | \
            sed "s/.*oe:key=\"\([^\"]*\)\".*REQUIRED:\([^\"]*\)\".*/    \1  →  \2/" | \
            while IFS= read -r line; do
                echo -e "  ${YELLOW}${line}${NC}"
            done
        echo ""
    else
        fatal "Failed to write template to ${OUTPUT_FILE}"
    fi
}

# =============================================================================
# REPORT
# =============================================================================

generate_report() {
    banner "Validation Summary"

    {
        echo "============================================================"
        echo "  Cisco CNC ovf-env.xml Tool Report"
        echo "  Generated : $(date)"
        echo "  File      : ${XML_FILE:-${OUTPUT_FILE}}"
        echo "============================================================"
        echo ""
        if [ "$MODE_GENERATE" = true ]; then
            echo "  ACTION: Template generated: ${OUTPUT_FILE}"
            echo ""
        fi
        if [ "$MODE_VALIDATE" = true ]; then
            if [ "${#ERRORS[@]}" -eq 0 ]; then
                echo "  VALIDATION RESULT: PASSED – No errors found."
            else
                echo "  VALIDATION RESULT: FAILED – ${#ERRORS[@]} error(s) found."
                echo ""
                echo "  Errors:"
                for e in "${ERRORS[@]}"; do echo "    [ERROR] $e"; done
            fi
            echo ""
            if [ "${#WARNINGS[@]}" -gt 0 ]; then
                echo "  Warnings (${#WARNINGS[@]}):"
                for w in "${WARNINGS[@]}"; do echo "    [WARN]  $w"; done
            fi
            echo ""
            if [ "${#INFO_ITEMS[@]}" -gt 0 ]; then
                echo "  Passed checks (${#INFO_ITEMS[@]}):"
                for i in "${INFO_ITEMS[@]}"; do echo "    [PASS]  $i"; done
            fi
        fi
        echo ""
        echo "  Full log : ${LOG_FILE}"
        echo "============================================================"
    } | tee -a "$LOG_FILE" > "$REPORT_FILE"

    echo ""
    echo -e "${CYAN}  Report : ${REPORT_FILE}${NC}"
    echo -e "${CYAN}  Log    : ${LOG_FILE}${NC}"

    # Exit with non-zero if validation errors found
    [ "$MODE_VALIDATE" = true ] && [ "${#ERRORS[@]}" -gt 0 ] && exit 1
    exit 0
}

# =============================================================================
# MAIN
# =============================================================================

init_log_paths
log_run_start "$@"
parse_args "$@"
load_network_conf_if_requested
require_xmllint

[ "$MODE_GENERATE" = true ] && generate_xml
[ "$MODE_VALIDATE" = true ] && validate_xml

generate_report
