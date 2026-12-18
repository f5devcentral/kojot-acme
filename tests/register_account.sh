#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2016,SC2015,SC2329
## Tests for --register-account <id> --ca <url> (f5_process_register_account): validation, terminal input,
## EAB only via a 0600 temp file (never argv/env/log/output), cleanup on success/failure/interrupt, direct iFile push
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${DIR}/lib.sh"

T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT

export F5_ACME_SOURCE_ONLY=1
source "${DIR}/../f5acmehandler.sh"
ACMEDIR="${T}/acme"   ## handler hardcodes ACMEDIR; override after sourcing
LOGFILE="${T}/acmehandler.log"
REPORT="${T}/report"
HANDLER_LOCKFILE="${T}/handler.lock"
DEBUGLOG=true
export STUB_DIR="${T}/stub"
export F5_ACME_SHM_DIR="${T}/shm"

ID="digicert-customer-a"
CA="https://acme.example.org/v2/acme/directory"
KID="kid-SECRETKID0123456789"
HMAC="hmacSECRETvalue_XYZ-0123456789abcdef"

## flock is not available everywhere the tests run; locking itself is covered by the run guard
flock() { return 0; }

## tmsh stub: ACTIVE, Standalone, iFiles stored in ${T}/ifile_<name>; every call is recorded
tmsh() {
   echo "$*" >> "${T}/tmsh.log"
   case "$*" in
      "show cm failover-status") echo "Status ACTIVE" ;;
      "show cm sync-status") echo "Standalone" ;;
      "list sys file ifile "*" -hidden")
         _n="${5}"; [[ -f "${T}/ifile_${_n}" ]] && echo "   cache-path ${T}/ifile_${_n}" ;;
      "list sys file ifile "*)
         _n="${5}"; [[ -f "${T}/ifile_${_n}" ]] && echo "sys file ifile ${_n} { }" || echo "was not found" ;;
      "create sys file ifile "*|"modify sys file ifile "*)
         ## TMSH_DROP=<ifile name>: simulate a push that silently does not update that iFile
         _n="${5}"; _src="${*: -1}"; [[ "${TMSH_DROP:-}" == "${_n}" ]] || cp "${_src#file://}" "${T}/ifile_${_n}" ;;
      *) : ;;
   esac
}

## dehydrated stub: records argv, environment, the --config file (content, mode, location); STUB_MODE picks the outcome
write_stub() {
   mkdir -p "${ACMEDIR}/bin" "${STUB_DIR}"
   cat > "${ACMEDIR}/bin/dehydrated" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "${STUB_DIR}/argv"
env > "${STUB_DIR}/env"
cfg=""; ca=""; prev=""
for a in "$@"; do
   [[ "${prev}" == "--config" ]] && cfg="${a}"
   [[ "${prev}" == "--ca" ]] && ca="${a}"
   prev="${a}"
done
echo "${cfg}" > "${STUB_DIR}/cfgpath"
cp "${cfg}" "${STUB_DIR}/cfgcopy"
stat -c %a "${cfg}" > "${STUB_DIR}/cfgmode"
case "${STUB_MODE:-success}" in
   fail) echo "ERROR: registration rejected by CA"; exit 1 ;;
   interrupt) kill -"${STUB_SIG:-INT}" "${PPID}"; sleep 1; exit 1 ;;
   success)
      ( . "${cfg}"
        h=$(echo "${ca}" | openssl base64 -e | tr -d '\n\r' | sed -e 's:=*$::g' -e 'y:+/:-_:')
        mkdir -p "${ACCOUNTDIR}/${h}"; echo "KEY" > "${ACCOUNTDIR}/${h}/account_key.pem"
        echo "{}" > "${ACCOUNTDIR}/${h}/registration_info.json" )
      echo "+ Registering account key with ACME server... Done!" ;;
esac
EOF
   chmod +x "${ACMEDIR}/bin/dehydrated"
}

setup() {
   rm -rf "${ACMEDIR}" "${STUB_DIR}" "${F5_ACME_SHM_DIR}" "${T}"/ifile_* "${T}/tmsh.log" "${LOGFILE}" "${REPORT}" "${T}/input" "${T}/out"
   mkdir -p "${ACMEDIR}/accounts" "${ACMEDIR}/dnsapi" "${F5_ACME_SHM_DIR}"
   : > "${LOGFILE}"; : > "${REPORT}"
   write_stub
   printf 'ACCOUNTDIR="%s"\nCONTACT_EMAIL=ops@example.org\nHOOK="${BASEDIR}/f5hook.sh"\n' "${ACMEDIR}/accounts_${ID}" > "${ACMEDIR}/config_${ID}"
   printf '%s\n%s\n' "${KID}" "${HMAC}" > "${T}/input"
   export F5_ACME_TTY="${T}/input"
   export STUB_MODE=success
}

## run the registration in a subshell (it may exit); stdout+stderr in ${T}/out; prints the exit code
reg() { ( f5_process_register_account "$@" ) > "${T}/out" 2>&1 < /dev/null; echo $?; }
snapshot() { (cd "${T}" && find . -path ./out -prune -o -print | LC_ALL=C sort); }
shm_files() { find "${F5_ACME_SHM_DIR}" -type f | wc -l | tr -d ' '; }
hash() { f5_account_hash "${CA}"; }

## register_rejects_invalid_id: exit != 0 and nothing created
for bad in "../x" "A" "a b" "" "-x" "x;y"; do
   setup
   BEFORE=$(snapshot)
   RC=$(reg "${bad}" "${CA}")
   assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "invalid id '${bad}' rejected"
   assert_eq "${BEFORE}" "$(snapshot)" "invalid id '${bad}' creates nothing"
   assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "invalid id '${bad}' does not call dehydrated"
done

## invalid CA url
for bad in "http://acme.example.org/dir" "https://a b" "https://x;rm" "https://x'y" "acme.example.org" ""; do
   setup
   RC=$(reg "${ID}" "${bad}")
   assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "invalid ca '${bad}' rejected"
   assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "invalid ca '${bad}' does not call dehydrated"
done

## register_requires_config_file
setup
rm -f "${ACMEDIR}/config_${ID}"
RC=$(reg "${ID}" "${CA}")
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "missing config_<id> rejected"
assert_contains "$(cat "${T}/out")" "config_${ID}" "missing config message names config_<id>"

## ACCOUNTDIR must be ${ACMEDIR}/accounts_<id> (absolute)
for ad in "" "accounts_${ID}" "${ACMEDIR}/accounts" "${ACMEDIR}/accounts_other" "/elsewhere/accounts_${ID}"; do
   setup
   printf 'ACCOUNTDIR="%s"\n' "${ad}" > "${ACMEDIR}/config_${ID}"
   RC=$(reg "${ID}" "${CA}")
   assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "ACCOUNTDIR '${ad}' rejected"
   assert_contains "$(cat "${T}/out")" "ACCOUNTDIR" "ACCOUNTDIR '${ad}' message mentions ACCOUNTDIR"
done

## config_<id> that still sets EAB is refused; a commented-out EAB line is fine
for line in "EAB_KID=abc" "  export EAB_HMAC_KEY=abc"; do
   setup
   printf '%s
' "${line}" >> "${ACMEDIR}/config_${ID}"
   RC=$(reg "${ID}" "${CA}")
   assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "config_<id> with '${line}' rejected"
   assert_contains "$(cat "${T}/out")" "EAB" "config_<id> with EAB: message mentions EAB"
   assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "config_<id> with EAB does not call dehydrated"
done
setup
printf '#EAB_KID=kid-1
# EAB_HMAC_KEY=abc
' >> "${ACMEDIR}/config_${ID}"
assert_eq "0" "$(reg "${ID}" "${CA}")" "commented-out EAB lines in config_<id> accepted"

## test hooks are honoured only with F5_ACME_SOURCE_ONLY: without it F5_ACME_TTY is ignored (no terminal -> refused)
setup
RC=$( ( unset F5_ACME_SOURCE_ONLY; f5_process_register_account "${ID}" "${CA}" ) > "${T}/out" 2>&1 < /dev/null; echo $? )
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "F5_ACME_TTY ignored without F5_ACME_SOURCE_ONLY"
assert_contains "$(cat "${T}/out")" "terminal" "F5_ACME_TTY ignored: terminal message"
assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "F5_ACME_TTY ignored: dehydrated not called"

## dehydrated runs without SHELLOPTS/BASH_ENV from the operator shell
setup
printf 'touch "%s"
' "${T}/bash_env_ran" > "${T}/bash_env"
RC=$( ( export BASH_ENV="${T}/bash_env" SHELLOPTS; f5_process_register_account "${ID}" "${CA}" ) > "${T}/out" 2>&1 < /dev/null; echo $? )
assert_eq "0" "${RC}" "registration with BASH_ENV/SHELLOPTS exported succeeds"
assert_eq "no" "$([[ -e "${T}/bash_env_ran" ]] && echo yes || echo no)" "BASH_ENV not sourced by dehydrated"
assert_eq "no" "$(grep -qE '^(BASH_ENV|SHELLOPTS)=' "${STUB_DIR}/env" && echo yes || echo no)" "BASH_ENV/SHELLOPTS not in dehydrated environment"
rm -f "${T}/bash_env" "${T}/bash_env_ran"

## pushed iFiles are read back: a push that silently misses the account key or config_<id> fails
for drop in f5_acme_account_state f5_acme_config_state; do
   setup
   ( cd "${ACMEDIR}" && tar -czf - ./accounts | base64 -w 0 > "${T}/ifile_f5_acme_account_state" )
   ( cd "${ACMEDIR}" && printf 'WELLKNOWN=/w
' > config && tar -czf - ./config | base64 -w 0 > "${T}/ifile_f5_acme_config_state" )
   RC=$( ( export TMSH_DROP="${drop}"; f5_process_register_account "${ID}" "${CA}" ) > "${T}/out" 2>&1 < /dev/null; echo $? )
   assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "push missing in ${drop} returns non-zero"
   assert_contains "$(cat "${T}/out")" "${drop}" "push missing in ${drop}: message names the iFile"
   assert_eq "no" "$(grep -q "pushed to iFile f5_acme_account_state. Run" "${T}/out" && echo yes || echo no)" "push missing in ${drop}: no success message"
done

## register_requires_tty: no terminal and no test hook -> refused before prompting/registering
setup
unset F5_ACME_TTY
RC=$(reg "${ID}" "${CA}")
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "no terminal rejected"
assert_contains "$(cat "${T}/out")" "terminal" "no terminal message"
assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "no terminal does not call dehydrated"

## empty EAB input refused
setup
printf '%s\n\n' "${KID}" > "${T}/input"
RC=$(reg "${ID}" "${CA}")
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "empty HMAC rejected"
assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "empty HMAC does not call dehydrated"

## EAB with characters that could break the sourced config refused
setup
printf '%s\n%s\n' "${KID}" "abc'\$(touch ${T}/pwned)" > "${T}/input"
RC=$(reg "${ID}" "${CA}")
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "HMAC with shell characters rejected"
assert_eq "no" "$([[ -e "${T}/pwned" ]] && echo yes || echo no)" "HMAC with shell characters not executed"

## register_passes_eab_via_tmpfile_not_args (+ success path)
setup
RC=$(reg "${ID}" "${CA}")
assert_eq "0" "${RC}" "registration succeeds"
ARGV=$(cat "${STUB_DIR}/argv" 2>/dev/null)
assert_contains "${ARGV}" "--register" "dehydrated called with --register"
assert_contains "${ARGV}" "--accept-terms" "dehydrated called with --accept-terms"
assert_contains "${ARGV}" "${CA}" "dehydrated called with the CA"
assert_eq "no" "$([[ "${ARGV}" == *"${KID}"* || "${ARGV}" == *"${HMAC}"* ]] && echo yes || echo no)" "EAB not in dehydrated argv"
assert_eq "no" "$(grep -qF -e "${KID}" -e "${HMAC}" "${STUB_DIR}/env" 2>/dev/null && echo yes || echo no)" "EAB not in dehydrated environment"
CFGPATH=$(cat "${STUB_DIR}/cfgpath" 2>/dev/null)
assert_eq "${F5_ACME_SHM_DIR}" "$(dirname "${CFGPATH:-/x/y}")" "temp config lives in the shm dir"
CFGCOPY=$(cat "${STUB_DIR}/cfgcopy" 2>/dev/null)
assert_contains "${CFGCOPY}" "EAB_KID=${KID}" "temp config contains EAB_KID"
assert_contains "${CFGCOPY}" "EAB_HMAC_KEY=${HMAC}" "temp config contains EAB_HMAC_KEY"
assert_contains "${CFGCOPY}" "ACCOUNTDIR=\"${ACMEDIR}/accounts_${ID}\"" "temp config is a copy of config_<id>"
assert_contains "${CFGCOPY}" "BASEDIR=${ACMEDIR}" "temp config keeps BASEDIR at ACMEDIR"
## mode check only where the filesystem reports POSIX modes (not on Windows/NTFS test hosts)
_probe="${T}/probe"; : > "${_probe}"; chmod 600 "${_probe}"
if [[ "$(stat -c %a "${_probe}")" == "600" ]]
then
   assert_eq "600" "$(cat "${STUB_DIR}/cfgmode" 2>/dev/null)" "temp config has mode 0600"
else
   echo "  skip - temp config mode 0600 (filesystem does not report POSIX modes)"
fi
assert_eq "yes" "$([[ -f "${ACMEDIR}/accounts_${ID}/$(hash)/account_key.pem" ]] && echo yes || echo no)" "account key exists"
assert_eq "0" "$(shm_files)" "temp file removed after success"
assert_eq "no" "$(grep -qF -e "EAB_HMAC_KEY=" "${ACMEDIR}/config_${ID}" && echo yes || echo no)" "config_<id> not modified with EAB"

## register_pushes_account_state (directly, without a regular run)
assert_eq "yes" "$([[ -s "${T}/ifile_f5_acme_account_state" ]] && echo yes || echo no)" "account state pushed to iFile"
LIST=$(base64 -d < "${T}/ifile_f5_acme_account_state" 2>/dev/null | tar tz 2>/dev/null)
assert_contains "${LIST}" "accounts_${ID}/$(hash)/account_key.pem" "iFile contains the new account key"

## register_does_not_log_eab: log, report and terminal output
for f in "${LOGFILE}" "${REPORT}" "${T}/out"; do
   assert_eq "no" "$(grep -qF -e "${KID}" -e "${HMAC}" "${f}" && echo yes || echo no)" "EAB not in $(basename "${f}")"
done
assert_contains "$(cat "${LOGFILE}")" "${ID}" "log records the registration outcome"
assert_eq "no" "$(grep -qF "Registering account key" "${LOGFILE}" && echo yes || echo no)" "dehydrated output not in log"

## already registered -> refused before prompting (one-time EAB is not wasted)
rm -f "${STUB_DIR}/argv"
RC=$(reg "${ID}" "${CA}")
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "already registered account rejected"
assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "already registered does not call dehydrated"

## incomplete earlier registration (account_key.pem without registration_info.json): refused, explained, not deleted
setup
mkdir -p "${ACMEDIR}/accounts_${ID}/$(hash)"; echo "KEY" > "${ACMEDIR}/accounts_${ID}/$(hash)/account_key.pem"
RC=$(reg "${ID}" "${CA}")
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "incomplete registration rejected"
assert_contains "$(cat "${T}/out")" "incomplete" "incomplete registration message"
assert_contains "$(cat "${T}/out")" "${ACMEDIR}/accounts_${ID}/$(hash)" "incomplete registration names the directory to remove"
assert_eq "yes" "$([[ -f "${ACMEDIR}/accounts_${ID}/$(hash)/account_key.pem" ]] && echo yes || echo no)" "incomplete registration leaves the directory alone"
assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "incomplete registration does not call dehydrated"

## config_<id> reaches iFile f5_acme_config_state without --local, also when a central config state already exists
setup
( cd "${ACMEDIR}" && printf 'WELLKNOWN=/w
' > config && tar -czf - ./config | base64 -w 0 > "${T}/ifile_f5_acme_config_state" )
RC=$(reg "${ID}" "${CA}")
assert_eq "0" "${RC}" "registration succeeds with an existing central config state"
CLIST=$(base64 -d < "${T}/ifile_f5_acme_config_state" 2>/dev/null | tar tz 2>/dev/null)
assert_contains "${CLIST}" "config_${ID}" "config state iFile contains config_<id>"
assert_contains "${CLIST}" "./config" "config state iFile still contains config"
LIST=$(base64 -d < "${T}/ifile_f5_acme_account_state" 2>/dev/null | tar tz 2>/dev/null)
assert_contains "${LIST}" "accounts_${ID}/$(hash)/account_key.pem" "account state pushed alongside the config state"

## register_removes_tmpfile_on_failure (and does not push)
setup
export STUB_MODE=fail
RC=$(reg "${ID}" "${CA}")
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "failed registration returns non-zero"
assert_eq "yes" "$([[ -f "${STUB_DIR}/cfgcopy" ]] && echo yes || echo no)" "failed registration did call dehydrated"
assert_eq "0" "$(shm_files)" "temp file removed after failure"
assert_eq "no" "$([[ -e "${T}/ifile_f5_acme_account_state" ]] && echo yes || echo no)" "failed registration does not push"
assert_eq "no" "$(grep -qF -e "${KID}" -e "${HMAC}" "${LOGFILE}" "${REPORT}" "${T}/out" && echo yes || echo no)" "EAB not logged on failure"

## register_removes_tmpfile_on_interrupt (INT, TERM, HUP)
## the exit code proves the signal trap ran (not the normal post-dehydrated cleanup, which returns 1)
declare -A SIGRC=([INT]=130 [TERM]=143 [HUP]=129)
for sig in INT TERM HUP; do
   setup
   export STUB_MODE=interrupt STUB_SIG="${sig}"
   RC=$(reg "${ID}" "${CA}")
   assert_eq "${SIGRC[${sig}]}" "${RC}" "interrupt (${sig}) handled by the trap"
   assert_eq "yes" "$([[ -f "${STUB_DIR}/cfgcopy" ]] && echo yes || echo no)" "interrupt (${sig}) happened during dehydrated"
   assert_eq "0" "$(shm_files)" "temp file removed after ${sig}"
   assert_eq "no" "$([[ -e "${REPORT}" ]] && echo yes || echo no)" "run report removed after ${sig}"
   assert_eq "no" "$([[ -e "${T}/ifile_f5_acme_account_state" ]] && echo yes || echo no)" "interrupt (${sig}) does not push"
done
unset STUB_SIG

## not ACTIVE -> refused
setup
tmsh_orig=$(declare -f tmsh)
tmsh() { echo "$*" >> "${T}/tmsh.log"; [[ "$*" == "show cm failover-status" ]] && echo "Status STANDBY"; return 0; }
RC=$(reg "${ID}" "${CA}")
assert_eq "no" "$([[ "${RC}" == "0" ]] && echo yes || echo no)" "standby unit rejected"
assert_eq "no" "$([[ -f "${STUB_DIR}/argv" ]] && echo yes || echo no)" "standby unit does not call dehydrated"
eval "${tmsh_orig}"

## f5_main: flag parsing, usage on missing --ca, no regular run
f5_process_handler_main() { touch "${T}/regular_run"; }
setup
RC=$( ( f5_main --register-account "${ID}" ) > "${T}/out" 2>&1 < /dev/null; echo $? )
assert_eq "1" "${RC}" "f5_main --register-account without --ca exits 1"
setup
RC=$( ( f5_main --register-account "${ID}" --ca "${CA}" ) > "${T}/out" 2>&1 < /dev/null; echo $? )
assert_eq "0" "${RC}" "f5_main --register-account <id> --ca <url> exits 0"
assert_eq "yes" "$([[ -f "${ACMEDIR}/accounts_${ID}/$(hash)/account_key.pem" ]] && echo yes || echo no)" "f5_main registers the account"
assert_eq "no" "$([[ -e "${T}/regular_run" ]] && echo yes || echo no)" "f5_main --register-account does not start a regular run"
assert_contains "$(f5_command_help 2>&1)" "--register-account" "usage documents --register-account"

t_summary
