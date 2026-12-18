#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2016,SC2015,SC2329
## Tests for --listaccounts output, default dehydrated --config path and config variable reset
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${DIR}/lib.sh"

T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

export F5_ACME_SOURCE_ONLY=1
source "${DIR}/../f5acmehandler.sh"
ACMEDIR="${T}/acme"   ## handler hardcodes ACMEDIR; override after sourcing
f5_process_errors() { :; }
mkdir -p "${ACMEDIR}"

## listaccounts: default dir (unchanged format) and a custom dir with account name
CA1="https://acme.example.org/dir1"; CA2="https://acme.example.org/dir2"
## directory names exactly as dehydrated builds them (CA url plus trailing newline)
E1=$(f5_account_hash "${CA1}")
E2=$(f5_account_hash "${CA2}")
mkdir -p "${ACMEDIR}/accounts/${E1}" "${ACMEDIR}/accounts_cust/${E2}"
OUT=$(f5_process_listaccounts)
assert_contains "${OUT}" "PROVIDER: ${CA1}" "listaccounts shows default provider"
assert_contains "${OUT}" "LOCATION: ${ACMEDIR}/accounts/${E1}" "listaccounts shows default location"
assert_contains "${OUT}" "PROVIDER: ${CA2}" "listaccounts shows custom provider"
assert_contains "${OUT}" "LOCATION: ${ACMEDIR}/accounts_cust/${E2}" "listaccounts shows custom location"
assert_contains "${OUT}" "ACCOUNT: accounts_cust" "listaccounts shows custom account name"
[[ "${OUT}" != *"ACCOUNT: accounts"$'\n'* ]] && pass "listaccounts default has no ACCOUNT line" || fail "listaccounts default has no ACCOUNT line"

## dehydrated default config uses ACMEDIR
ACMEDIR="${T}/acme"; mkdir -p "${ACMEDIR}/bin"
printf '#!/usr/bin/env bash\necho "$@"\n' > "${ACMEDIR}/bin/dehydrated"; chmod +x "${ACMEDIR}/bin/dehydrated"
assert_contains "$(f5_process_dehydrated --cron | tail -n 1)" "--config ${ACMEDIR}/config" "dehydrated default config uses ACMEDIR"
assert_eq "--cron --config /x" "$(f5_process_dehydrated --cron --config /x | tail -n 1)" "dehydrated explicit config untouched"

## config reset between domains
printf 'EAB_KID=k\nEAB_HMAC_KEY=h\nACCOUNTDIR=/a\nCONTACT_EMAIL=a@b\nDNSAPI=x\nWELLKNOWN=/w\nHOOK=h\n' > "${T}/cfgA"
printf 'WELLKNOWN=/w\nHOOK=h\n' > "${T}/cfgB"
f5_process_config_file "--ca x --config ${T}/cfgA"
assert_eq "k|/a|a@b|x|h" "${EAB_KID}|${ACCOUNTDIR}|${CONTACT_EMAIL}|${DNSAPI}|${EAB_HMAC_KEY}" "config A sets variables"
f5_process_config_file "--ca x --config ${T}/cfgB"
assert_eq "|||" "${EAB_KID}|${ACCOUNTDIR}|${CONTACT_EMAIL}|${EAB_HMAC_KEY}" "config B does not inherit EAB/ACCOUNTDIR/CONTACT_EMAIL from A"

## DNSAPI is not reset: a record whose --config does not set it keeps the default config's DNSAPI (dns-01 hook reads it)
printf 'DNSAPI=dns_default
WELLKNOWN=/w
HOOK=h
' > "${ACMEDIR}/config"
f5_load_run_settings
f5_process_config_file "--ca x --config ${T}/cfgB"
assert_eq "dns_default" "${DNSAPI}" "default config DNSAPI reaches a record whose config does not set it"
f5_process_config_file "--ca x --config ${T}/cfgA"
assert_eq "x" "${DNSAPI}" "record config DNSAPI overrides the default"

t_summary
