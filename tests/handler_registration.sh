#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2016,SC2015,SC2329
## Tests for the registration check at the real call site (f5_process_handler_main -> IFS=";" record loop ->
## f5_process_handler_config): default accountdir auto-registers, custom ACCOUNTDIR without a key is skipped with a PANIC
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${DIR}/lib.sh"

T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

export F5_ACME_SOURCE_ONLY=1
source "${DIR}/../f5acmehandler.sh"
ACMEDIR="${T}/acme"   ## handler hardcodes ACMEDIR; override after sourcing
LOGFILE="${T}/acmehandler.log"
REPORT="${T}/report"
export CALLS="${T}/dehydrated.calls"

URL="https://acme.example-ca.com/v2/acme/directory"
LE="https://acme-v02.api.letsencrypt.org/directory"

## no jitter/lock, no sleeping between batches
f5_run_guard() { :; }

## tmsh stub: ACTIVE + Standalone (no iFile sync), no certificates, dg_acme_config from ${T}/dg (one-line format)
tmsh() {
   local IFS=" "   ## the handler calls tmsh while IFS=";"
   case "$*" in
      "show cm failover-status") echo "Status ACTIVE" ;;
      "show cm sync-status") echo "Standalone" ;;
      "list ltm data-group internal /Common/dg_acme_config one-line") cat "${T}/dg" ;;
      "list ltm data-group internal /Common/dg_acme_config") echo "ltm data-group internal dg_acme_config { }" ;;
      *) : ;;
   esac
}

## dehydrated stub: one line per call; --register creates the account key in the account dir of its --config (or default)
setup() {
   rm -rf "${ACMEDIR}" "${CALLS}" "${LOGFILE}" "${REPORT}"
   mkdir -p "${ACMEDIR}/bin" "${ACMEDIR}/dnsapi"
   : > "${LOGFILE}"; : > "${REPORT}"; : > "${CALLS}"
   printf 'WELLKNOWN=/w\nHOOK=h\n' > "${ACMEDIR}/config"
   cat > "${ACMEDIR}/bin/dehydrated" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "${CALLS}"
EOF
   chmod +x "${ACMEDIR}/bin/dehydrated"
}

records() {
   ## tmsh one-line output: values with spaces are quoted, exactly as on the BIG-IP
   local r="" kv
   for kv in "$@"; do r="${r} ${kv%%=*} { data \"${kv#*=}\" }"; done
   echo "ltm data-group internal dg_acme_config { records {${r} } type string }"
}

## custom ACCOUNTDIR without account_key.pem: PANIC, no --register, record skipped; default record auto-registers
setup
printf 'ACCOUNTDIR="%s"\nWELLKNOWN=/w\nHOOK=h\n' "${ACMEDIR}/accounts_cust-a" > "${ACMEDIR}/config_cust-a"
mkdir -p "${ACMEDIR}/accounts_cust-a/$(f5_account_hash "${URL}")"   ## leftover dir from a failed attempt
records "a.example.com=--ca ${URL} --config ${ACMEDIR}/config_cust-a" "b.example.com=--ca ${LE}" > "${T}/dg"
( f5_process_handler_main ) > "${T}/out" 2>&1
C=$(cat "${CALLS}")
assert_eq "no" "$(grep -q -- "--register.*config_cust-a" "${CALLS}" && echo yes || echo no)" "custom accountdir without key: no --register"
assert_eq "no" "$(grep -q -- "-d a.example.com" "${CALLS}" && echo yes || echo no)" "custom accountdir without key: record skipped"
assert_contains "$(cat "${LOGFILE}")" "PANIC" "custom accountdir without key: PANIC logged"
assert_contains "$(cat "${LOGFILE}")" "--register-account cust-a --ca ${URL}" "PANIC names the --register-account command"
assert_contains "$(cat "${REPORT}" 2>/dev/null)$(cat "${LOGFILE}")" "a.example.com" "PANIC names the domain"
assert_contains "${C}" "--register --accept-terms --ca ${LE} --config ${ACMEDIR}/config" "default record still auto-registers"
assert_contains "${C}" "-d b.example.com" "default record still processed"

## custom ACCOUNTDIR outside the accounts_* pattern (upstream EAB-in-config method, e.g. zerossl): auto-registers as before
setup
printf 'ACCOUNTDIR="%s"
WELLKNOWN=/w
HOOK=h
' "${ACMEDIR}/zerossl" > "${ACMEDIR}/config_zerossl"
records "z.example.com=--ca ${URL} --config ${ACMEDIR}/config_zerossl" > "${T}/dg"
( f5_process_handler_main ) > "${T}/out" 2>&1
assert_contains "$(cat "${CALLS}")" "--register --accept-terms --ca ${URL} --config ${ACMEDIR}/config_zerossl" "non-accounts_* custom dir: auto-registers"
assert_contains "$(cat "${CALLS}")" "-d z.example.com" "non-accounts_* custom dir: record processed"
assert_eq "no" "$(grep -q "PANIC" "${LOGFILE}" && echo yes || echo no)" "non-accounts_* custom dir: no PANIC"

## custom ACCOUNTDIR with account_key.pem: no --register, record processed
setup
printf 'ACCOUNTDIR="%s"\nWELLKNOWN=/w\nHOOK=h\n' "${ACMEDIR}/accounts_cust-a" > "${ACMEDIR}/config_cust-a"
mkdir -p "${ACMEDIR}/accounts_cust-a/$(f5_account_hash "${URL}")"; touch "${ACMEDIR}/accounts_cust-a/$(f5_account_hash "${URL}")/account_key.pem"
records "a.example.com=--ca ${URL} --config ${ACMEDIR}/config_cust-a" > "${T}/dg"
( f5_process_handler_main ) > "${T}/out" 2>&1
assert_eq "no" "$(grep -q -- "--register" "${CALLS}" && echo yes || echo no)" "registered custom account: no --register"
assert_contains "$(cat "${CALLS}")" "-d a.example.com" "registered custom account: record processed"
assert_eq "no" "$(grep -q "PANIC" "${LOGFILE}" && echo yes || echo no)" "registered custom account: no PANIC"

## default accountdir: empty hash dir (failed earlier registration) -> registers again, as before
setup
mkdir -p "${ACMEDIR}/accounts/$(f5_account_hash "${LE}")"
records "b.example.com=--ca ${LE}" > "${T}/dg"
( f5_process_handler_main ) > "${T}/out" 2>&1
assert_contains "$(cat "${CALLS}")" "--register --accept-terms --ca ${LE}" "default empty hash dir: auto-registers"

## default accountdir with key: no --register
setup
mkdir -p "${ACMEDIR}/accounts/$(f5_account_hash "${LE}")"; touch "${ACMEDIR}/accounts/$(f5_account_hash "${LE}")/account_key.pem"
records "b.example.com=--ca ${LE}" > "${T}/dg"
( f5_process_handler_main ) > "${T}/out" 2>&1
assert_eq "no" "$(grep -q -- "--register" "${CALLS}" && echo yes || echo no)" "default registered: no --register"
assert_contains "$(cat "${CALLS}")" "-d b.example.com" "default registered: record processed"

## --config without ACCOUNTDIR in ACMEDIR resolves to ${ACMEDIR}/accounts: default behaviour (auto-register)
setup
printf 'WELLKNOWN=/w\nHOOK=h\n' > "${ACMEDIR}/config_plain"
records "c.example.com=--ca ${LE} --config ${ACMEDIR}/config_plain" > "${T}/dg"
( f5_process_handler_main ) > "${T}/out" 2>&1
assert_contains "$(cat "${CALLS}")" "--register --accept-terms --ca ${LE} --config ${ACMEDIR}/config_plain" "config without ACCOUNTDIR: auto-registers"

t_summary
