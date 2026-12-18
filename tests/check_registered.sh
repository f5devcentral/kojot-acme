#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2016,SC2015,SC2329
## Tests for f5_account_hash and f5_process_check_registered
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${DIR}/lib.sh"

T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

export F5_ACME_SOURCE_ONLY=1
source "${DIR}/../f5acmehandler.sh"
ACMEDIR="${T}/acme"   ## handler hardcodes ACMEDIR; override after sourcing
mkdir -p "${ACMEDIR}/accounts"

URL="https://acme.digicert.com/v2/acme/directory"

## Reference: dehydrated's own pipeline (bin/dehydrated line 522 + urlbase64)
ref_hash() { echo "$1" | openssl base64 -e | tr -d '\n\r' | sed -e 's:=*$::g' -e 'y:+/:-_:'; }

## an existing hash dir without account_key.pem is NOT registered (dehydrated creates the dir on every call
## and leaves it behind after a failed registration)
mkdir -p "${ACMEDIR}/accounts/$(f5_account_hash "${URL}")"
assert_eq "notfound" "$(f5_process_check_registered "--ca ${URL}")" "empty hash dir notfound"

## default account, no --config
mkdir -p "${ACMEDIR}/accounts/$(f5_account_hash "${URL}")"; touch "${ACMEDIR}/accounts/$(f5_account_hash "${URL}")/account_key.pem"
assert_eq "found" "$(f5_process_check_registered "--ca ${URL}")" "default account found"
assert_eq "notfound" "$(f5_process_check_registered "--ca https://other.example/dir")" "default account notfound"

## custom ACCOUNTDIR
echo "ACCOUNTDIR=${T}/accounts_x" > "${T}/config_x"
assert_eq "notfound" "$(f5_process_check_registered "--ca ${URL} --config ${T}/config_x")" "custom accountdir notfound"
mkdir -p "${T}/accounts_x/$(f5_account_hash "${URL}")"; touch "${T}/accounts_x/$(f5_account_hash "${URL}")/account_key.pem"
assert_eq "found" "$(f5_process_check_registered "--ca ${URL} --config ${T}/config_x")" "custom accountdir found"

## --config without ACCOUNTDIR: dehydrated uses dirname(config)/accounts (not ACMEDIR/accounts)
mkdir -p "${T}/na"
echo "KEY_ALGO=rsa" > "${T}/na/config_noacct"
assert_eq "notfound" "$(f5_process_check_registered "--ca ${URL} --config ${T}/na/config_noacct")" "config without ACCOUNTDIR notfound (ACMEDIR/accounts ignored)"
mkdir -p "${T}/na/accounts/$(f5_account_hash "${URL}")"; touch "${T}/na/accounts/$(f5_account_hash "${URL}")/account_key.pem"
assert_eq "found" "$(f5_process_check_registered "--ca ${URL} --config ${T}/na/config_noacct")" "config without ACCOUNTDIR uses dirname(config)/accounts"

## ACCOUNTDIR referencing BASEDIR
mkdir -p "${T}/sub"
echo 'ACCOUNTDIR="${BASEDIR}/accounts_b"' > "${T}/sub/config_b"
assert_eq "notfound" "$(f5_process_check_registered "--ca ${URL} --config ${T}/sub/config_b")" "BASEDIR accountdir notfound"
mkdir -p "${T}/sub/accounts_b/$(f5_account_hash "${URL}")"; touch "${T}/sub/accounts_b/$(f5_account_hash "${URL}")/account_key.pem"
assert_eq "found" "$(f5_process_check_registered "--ca ${URL} --config ${T}/sub/config_b")" "BASEDIR accountdir found"

## missing config file
OUT="$(f5_process_check_registered "--ca ${URL} --config ${T}/nonexistent")"; RC=$?
assert_eq "notfound" "${OUT}" "missing config notfound"
assert_eq "0" "${RC}" "missing config exit 0"

## hash equals dehydrated
for u in "${URL}" "https://acme.sectigo.com/v2/DV" "https://x.example/a?b=>>>" "https://x.example/???" "https://acme-v02.api.letsencrypt.org/directory"; do
   assert_eq "$(ref_hash "$u")" "$(f5_account_hash "$u")" "hash matches dehydrated for $u"
done
assert_contains "$(f5_account_hash "https://x.example/a?b=>>>")$(f5_account_hash "https://x.example/???")" "-" "plus replaced"
assert_contains "$(f5_account_hash "https://x.example/a?b=>>>")$(f5_account_hash "https://x.example/???")" "_" "slash replaced"

t_summary
