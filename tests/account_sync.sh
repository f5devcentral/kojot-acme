#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2016,SC2015,SC2329
## Tests for f5_account_dirs and the HA account-state sync (f5_process_put_configs / f5_process_get_configs)
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${DIR}/lib.sh"

T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

export F5_ACME_SOURCE_ONLY=1
source "${DIR}/../f5acmehandler.sh"
ACMEDIR="${T}/acme"   ## handler hardcodes ACMEDIR; override after sourcing
f5_process_errors() { :; }

## tmsh stub: no iFile exists until created; create/modify store the source-path file in ${T}/ifile
tmsh() {
   case "$*" in
      "show cm sync-status") echo "Standalone" ;;
      "list sys file ifile f5_acme_account_state -hidden") [[ -f "${T}/ifile" ]] && echo "   cache-path ${T}/ifile" ;;
      "list sys file ifile f5_acme_account_state") [[ -f "${T}/ifile" ]] || echo "was not found" ;;
      "list sys file ifile"*) echo "was not found" ;;
      "create sys file ifile f5_acme_account_state source-path "*|"modify sys file ifile f5_acme_account_state source-path "*)
         _src="${*: -1}"; cp "${_src#file://}" "${T}/ifile" ;;
      *) : ;;
   esac
}

reset_acme() { rm -rf "${ACMEDIR}" "${T}/ifile"; mkdir -p "${ACMEDIR}/accounts/h1" "${ACMEDIR}/dnsapi"; echo reg > "${ACMEDIR}/accounts/h1/registration_info.json"; }

## default only: exactly one path
reset_acme
assert_eq "./accounts" "$(f5_account_dirs)" "account_dirs default only"

## default + custom, sorted, files named accounts* are ignored
mkdir -p "${ACMEDIR}/accounts_b/h2" "${ACMEDIR}/accounts_a/h3"
touch "${ACMEDIR}/accounts.b64"
assert_eq "./accounts ./accounts_a ./accounts_b" "$(f5_account_dirs | tr '\n' ' ' | sed 's/ $//')" "account_dirs lists default and custom sorted"

## default-only tar/checksum behaviour identical to the previous hardcoded form
reset_acme
OLDSUM=$(find "${ACMEDIR}/accounts" -type f \( -path "*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
assert_eq "${OLDSUM}" "$(f5_account_checksum)" "checksum identical to old form with default accounts only"
OLDTAR=$(cd "${ACMEDIR}" && tar -cf - "./accounts/" | md5sum)
mapfile -t _ad < <(f5_account_dirs)
NEWTAR=$(cd "${ACMEDIR}" && tar -cf - "${_ad[@]}" | md5sum)
assert_eq "${OLDTAR}" "${NEWTAR}" "tar identical to old form with default accounts only"

## checksum changes when a custom account appears
mkdir -p "${ACMEDIR}/accounts_x/h9"; echo k > "${ACMEDIR}/accounts_x/h9/account_key.pem"
assert_eq "no" "$([[ "$(f5_account_checksum)" == "${OLDSUM}" ]] && echo yes || echo no)" "checksum covers custom account dirs"

## put -> iFile contains custom account, traversal check passes, old extraction works
ISHA=0; SAVECONFIG=no; ACCTSTARTSUM="x"; ACCTSTATEEXISTS="yes"
f5_process_put_configs >/dev/null 2>&1
assert_eq "yes" "$([[ -s "${T}/ifile" ]] && echo yes || echo no)" "put pushed account state to iFile"
LIST=$(base64 -d < "${T}/ifile" | tar tz)
assert_contains "${LIST}" "accounts_x/h9/account_key.pem" "tar contains accounts_x"
assert_contains "${LIST}" "accounts/h1/registration_info.json" "tar contains default accounts"
assert_eq "no" "$(echo "${LIST}" | grep -qE '(^|/)\.\.(/|$)' && echo yes || echo no)" "traversal check accepts tar"
OLD="${T}/old"; mkdir -p "${OLD}"
(cd "${OLD}" && base64 -d < "${T}/ifile" | tar xz); RC=$?
assert_eq "0" "${RC}" "old plain tar xz extraction ok"
assert_eq "yes" "$([[ -f "${OLD}/accounts_x/h9/account_key.pem" ]] && echo yes || echo no)" "old extraction yields custom account"

## get -> restores custom account into the working directory and sets start checksum
rm -rf "${ACMEDIR}"; mkdir -p "${ACMEDIR}/dnsapi"
( cd "${ACMEDIR}" && SAVECONFIG=yes LOCALCONFIG=yes f5_process_get_configs >/dev/null 2>&1 )
assert_eq "yes" "$([[ -f "${ACMEDIR}/accounts_x/h9/account_key.pem" ]] && echo yes || echo no)" "get restores custom account"

t_summary
