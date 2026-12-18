#!/usr/bin/env bash

## F5 BIG-IP ACME Client (Dehydrated) Handler Utility
## Maintainer: kevin-at-f5-dot-com
## Version: 20261118-1
## Description: Wrapper utility script for Dehydrated ACME client
## 
## Configuration and installation: 
##    - Install: curl -s https://raw.githubusercontent.com/kevingstewart/f5acmehandler-bash/main/install.sh | bash
##    - Update global config data group (dg_acme_config) - [domain] := --ca [acme-provider-url] [--config [config-path]]
##        www.foo.com := --ca https://acme-v02.api.letsencrypt.org/directory
##        www.bar.com := --ca https://acme.zerossl.com/v2/DV90 --config /shared/acme/config_www_example_com
##        www.baz.com := --ca https://acme.locallab.com:9000/directory -a rsa
##    - Update client config file (/shared/acme/config), and/or create new config files per provider as needed (name must start with "config_")
##    - Create HTTP VIPs to match corresponding HTTPS VIPs, and attach iRule (acme_handler_rule)
##    - Perform an initial fetch: cd /shared/acme && ./f5acmehandler.sh
##    - Set a cron-based schedule: cd /shared/acme && ./f5acmehandler.sh --schedule "00 04 * * 1"


## PLEASE DO NOT EDIT THIS SCRIPT ##


## ================================================== ##
## FUNCTIONS ======================================== ##
## ================================================== ##

## Static processing variables - do not touch
export ACMEDIR="/shared/acme"
#export  STANDARD_OPTIONS="-x -k ${ACMEDIR}/f5hook.sh -t http-01"
export STANDARD_OPTIONS="-x -k ${ACMEDIR}/f5hook.sh"
export REGISTER_OPTIONS="--register --accept-terms"
export LOGFILE=/var/log/acmehandler
export DGCONFIG="/Common/dg_acme_config"
export SYSLOG=""
export FORCERENEW="no"
export SINGLEDOMAIN=""
export ACCTSTATEEXISTS="no"
export CONFSTATEEXISTS="no"
export THISCONFIG=""
export SAVECONFIG="no"
export LOCALCONFIG="no"
export ENABLE_REPORTING=false
export FORCE_SYNC=false
export DEVICE_GROUP=""
export MAILHUB=""
export USESTARTTLS=no
export USETLS=no
export AUTHUSER=""
export AUTHPASS=""
export TLS_CA_FILE=""
export REPORT_FROM=""
export REPORT_TO=""
export REPORT_SUBJECT=""
export FROMLINEOVERRIDE=no
export REPORT=""
export HASCHANGED="false"
export ALIAS=""
export SYSLOG=""
export ACME_METHOD="http-01"
export ZEROCYCLE=3
export DNS_DELAY=10
export DNS_2_PHASE=false
export INTERACTIVE="false"
export DEBUGLOG=false
export INFOLOG=true
export REPORT_FILE=""
export ERRORLOG=true
export CHECK_REVOCATION=false
export ALWAYS_GENERATE_KEY=false
export THRESHOLD=30
export OCSP_MUST_STAPLE="yes"
export CONTACT_EMAIL=admin@foo.com
export KEYSIZE="2048"
export KEY_ALGO=rsa
export CURL_OPTS="--http1.1"
export DNSAPI=""
export RENEW_DAYS="30"
export OCSP_FETCH="yes"
export OCSP_DAYS=5
export FULLCHAIN=true
export CREATEPROFILE=false
export WELLKNOWN="/tmp/wellknown"
export ORDER_TIMEOUT=0
export VALIDATION_TIMEOUT=0
export CERT_OCSP=""
export CERT_ISSUER=""
export REPORT
export VERBOSE="no"
export DEVICEHOOK=""
export DNSALIAS=""

## Cluster-stability settings (overridable in the global config file)
export HANDLER_LOCKFILE="/var/run/f5acmehandler.lock"
export START_JITTER_MAX=60          ## max random start delay (s) for scheduled runs; 0 disables
export BATCH_SIZE=10                ## renewals per batch; 0 disables batching
export BATCH_PAUSE=30               ## seconds to pause between batches
export MAX_RENEWALS_PER_RUN=0       ## max renewals started per run; 0 = unlimited (remainder is picked up next run)
export DEFAULT_ACME_WAIT=120        ## replaces ORDER_TIMEOUT/VALIDATION_TIMEOUT=0 (= wait forever)
export TIMEOUT_OPTIONS=""
export RENEWALS_STARTED=0
export DRYRUN="no"
export STAT_TOTAL=0
export STAT_DONE=0
export STAT_SKIPPED=0
export STAT_DEFERRED=0
export STAT_ERRORS=0
export RUN_START=0
export CERT_CACHE_FILE=""
export CERT_CACHE_OK="false"
declare -A CERT_RENEWED=()

## Function: process_errors --> print error and debug logs to the log file
f5_process_errors() {
   local ERR="${1}"
   timestamp=$(date +%F_%T)
   if [[ "$ERR" =~ ^"ERROR" && "$ERRORLOG" == "true" ]]; then echo "    $ERR" >> ${REPORT} && echo -e ">> [${timestamp}]  ${ERR}" >> ${LOGFILE}; if [ -n "$SYSLOG" ]; then /usr/bin/logger -p "${SYSLOG}" "ACME LOG: [${timestamp}]  ${ERR}"; fi; fi
   if [[ "$ERR" =~ ^"INFO" && "$INFOLOG" == "true" ]]; then echo -e ">> [${timestamp}]  ${ERR}" >> ${LOGFILE}; if [ -n "$SYSLOG" ]; then /usr/bin/logger -p "${SYSLOG}" "ACME LOG: [${timestamp}] ${ERR}"; fi; fi
   if [[ "$ERR" =~ ^"DEBUG" && "$DEBUGLOG" == "true" ]]; then echo -e ">> [${timestamp}]  ${ERR}" >> ${LOGFILE}; if [ -n "$SYSLOG" ]; then /usr/bin/logger -p "${SYSLOG}" "ACME LOG: [${timestamp}] ${ERR}"; fi; fi
   if [[ "$ERR" =~ ^"PANIC" ]]; then echo "    $ERR" >> ${REPORT} && echo -e ">> [${timestamp}]  ${ERR}" >> ${LOGFILE}; if [ -n "$SYSLOG" ]; then /usr/bin/logger -p "${SYSLOG}" "ACME LOG: [${timestamp}] ${ERR}"; fi; fi
   if [[ "$VERBOSE" == "yes" ]]; then echo -e ">> [${timestamp}]  ${ERR}" && echo -e ">> [${timestamp}]  ${ERR}" >> ${LOGFILE}; if [ -n "$SYSLOG" ]; then /usr/bin/logger -p "${SYSLOG}" "ACME LOG: [${timestamp}] ${ERR}"; fi; fi
}

export -f f5_process_errors

## Function: process_dehydrated --> call dehydrated ACME client
f5_process_dehydrated() {
   # ./bin/dehydrated "${@:-}"
   # cmd="${@:-}"
   
   local IFS=' '
   local dehcmd="$*"
   echo "first dehcmd: ${dehcmd}"

   ## Strip --dnsalias and its value if present
   dehcmd=$(echo "$dehcmd" | sed 's/ --dnsalias [^ ]*//')

   ## Add default --config if not specified
   if ! echo "$dehcmd" | grep -q -- '--config'; then
      dehcmd="$dehcmd --config ${ACMEDIR}/config"
   fi

   ## Split string into array and run Dehydrated request
   read -ra cmd_array <<< "$dehcmd"
   ${ACMEDIR}/bin/dehydrated "${cmd_array[@]}"
   
   # if [[ ! "${@:-}" =~ "--config " ]]
   # then 
   #    # ${ACMEDIR}/bin/dehydrated "${@:-}" --config /shared/acme/config
   # else
   #    # ${ACMEDIR}/bin/dehydrated "${@:-}"
   # fi
   # ${ACMEDIR}/bin/dehydrated "$dehcmd"
}

## Function: process_report --> generate and send report via SMTP (requires)
f5_process_report() {
   local TMPREPORT="${1}"

   ## Only process reporting if config_reporting file exists and ENABLE_REPORTING is true
   if [[ -f "${ACMEDIR}/config_reporting" ]]
   then
      . "${ACMEDIR}/config_reporting"
      if [[ "$ENABLE_REPORTING" == "true" ]]
      then
         echo -e "From: ${REPORT_FROM}\nSubject: ${REPORT_SUBJECT}\n\n$(echo -e $(cat ${TMPREPORT}))" | /usr/sbin/ssmtp -C "${ACMEDIR}/config_reporting" "${REPORT_TO}"
      fi   
   fi
   # echo -e $(cat ${TMPREPORT})

   ## Optionally keep a copy of the report of the latest run on disk (independent of e-mail reporting)
   if [[ -n "${REPORT_FILE}" ]]
   then
      cp "${TMPREPORT}" "${REPORT_FILE}" 2>/dev/null && chmod 600 "${REPORT_FILE}" || f5_process_errors "ERROR: Could not write the report to ${REPORT_FILE}\n"
   fi
}


## Function: log_summary --> one INFO line (log file + report) with the totals of this run
f5_log_summary() {
   local line="SUMMARY: total=${STAT_TOTAL} checked=${STAT_DONE} renewals_started=${RENEWALS_STARTED} skipped_within_threshold=${STAT_SKIPPED} deferred=${STAT_DEFERRED} acme_errors=${STAT_ERRORS} duration=$(( SECONDS - RUN_START ))s"
   f5_process_errors "INFO ${line}\n"
   echo -e "\n  ${line}" >> ${REPORT}
}


## Function: process_base64_decode --> performs base64 decode addressing any erroneous padding in input
f5_process_base64_decode() {
   echo "${1}"==== | fold -w 4 | sed '$ d' | tr -d '\n' | base64 --decode
}


## Function: process_config_file --> source values from the default or a defined config file
f5_process_config_file() {
   local COMMAND="${1}"
      
   ## Set default values
   THRESHOLD=30
   ALWAYS_GENERATE_KEY=false
   FULLCHAIN=true
   ERRORLOG=true
   DEBUGLOG=false
   CHECK_REVOCATION=false
   ACME_METHOD="http-01"

   ## Reset per-record values so a previous domain's config cannot leak into this one
   ## (DNSAPI is deliberately not reset: a config without DNSAPI keeps the DNSAPI that is current in the run (normally
   ## that of /shared/acme/config) - unchanged from earlier versions)
   # shellcheck disable=SC2034  # consumed by the sourced per-record config / dehydrated, only reset here
   EAB_KID=""
   EAB_HMAC_KEY=""
   ACCOUNTDIR=""
   CONTACT_EMAIL=""

   ## Extract --config value and read config values
   if [[ "$COMMAND" =~ "--config " ]]; then COMMAND_CONFIG=$(echo "$COMMAND" | sed -E 's/.*(--config+\s[^[:space:]]+).*/\1/g;s/"//g'); else COMMAND_CONFIG=""; fi
   if [[ "$COMMAND_CONFIG" == "" ]]
   then
      ## No config specified --> source from the default config file
      . "${ACMEDIR}/config"

      ## Test if WELLKNOWN entry are included in file, add if missing
      if ! grep -q "WELLKNOWN=" "${ACMEDIR}/config"
      then 
         echo "WELLKNOWN=\"/tmp/wellknown\"" >> "${ACMEDIR}/config"
      fi
      ## Test if HOOK entry are included in file, add if missing
      if ! grep -q "HOOK=" "${ACMEDIR}/config"
      then 
         echo "HOOK=\"\${BASEDIR}/f5hook.sh\"" >> "${ACMEDIR}/config"
      fi
   else
      ## Alternate config specified --> source from this alternate config file
      THIS_COMMAND_CONFIG=$(echo ${COMMAND_CONFIG} | sed -E 's/--config //')
      if [[ ! -f "${THIS_COMMAND_CONFIG}" ]]
      then
         f5_process_errors "PANIC: Specified config file for (${DOMAIN}) does not exist (${THIS_COMMAND_CONFIG})\n"
         echo "    PANIC: Specified config file for (${DOMAIN}) does not exist (${THIS_COMMAND_CONFIG})." >> ${REPORT}
         continue
      else
         . "${THIS_COMMAND_CONFIG}"
      fi

      ## Test if WELLKNOWN entry are included in file, add if missing
      if ! grep -q "WELLKNOWN=" "${THIS_COMMAND_CONFIG}"
      then 
         echo "WELLKNOWN=\"/tmp/wellknown\"" >> "${THIS_COMMAND_CONFIG}"
      fi
      ## Test if HOOK entry are included in file, add if missing
      if ! grep -q "HOOK=" "${THIS_COMMAND_CONFIG}"
      then 
         echo "HOOK=\"\${BASEDIR}/f5hook.sh\"" >> "${THIS_COMMAND_CONFIG}"
      fi
   fi

   ## Never wait forever on the ACME server: a hung run holds the lock and the challenge data group entry
   [[ "${ORDER_TIMEOUT}" =~ ^[1-9][0-9]*$ ]] || ORDER_TIMEOUT="${DEFAULT_ACME_WAIT}"
   [[ "${VALIDATION_TIMEOUT}" =~ ^[1-9][0-9]*$ ]] || VALIDATION_TIMEOUT="${DEFAULT_ACME_WAIT}"
   TIMEOUT_OPTIONS="--order-timeout ${ORDER_TIMEOUT} --validation-timeout ${VALIDATION_TIMEOUT}"
}


## Function: load_run_settings --> read global stability settings from the default config file
f5_load_run_settings() {
   if [[ -f "${ACMEDIR}/config" ]]; then . "${ACMEDIR}/config"; fi
   [[ "${START_JITTER_MAX}" =~ ^[0-9]+$ ]] || START_JITTER_MAX=60
   [[ "${BATCH_SIZE}" =~ ^[0-9]+$ ]] || BATCH_SIZE=10
   [[ "${BATCH_PAUSE}" =~ ^[0-9]+$ ]] || BATCH_PAUSE=30
   [[ "${MAX_RENEWALS_PER_RUN}" =~ ^[0-9]+$ ]] || MAX_RENEWALS_PER_RUN=0
}


## Function: run_guard --> random start delay for scheduled runs and a single-instance lock
## Scheduled runs on many devices/clusters must not start in the same second, and two runs must never overlap.
f5_run_guard() {
   if [[ "${INTERACTIVE}" != "true" && -z "${SINGLEDOMAIN}" && "${START_JITTER_MAX}" -gt 0 ]]
   then
      local delay=$(( RANDOM % (START_JITTER_MAX + 1) ))
      f5_process_errors "DEBUG (handler: run guard) start jitter ${delay}s\n"
      sleep "${delay}"
   fi

   exec 9>"${HANDLER_LOCKFILE}" || { f5_process_errors "PANIC: Cannot open lock file ${HANDLER_LOCKFILE}\n"; exit 1; }
   if ! flock -n 9
   then
      f5_process_errors "PANIC: Another f5acmehandler run is in progress. Skipping this run (pending domains are handled by the next scheduled run).\n"
      echo -e "\nAnother f5acmehandler run is in progress. Skipping this run.\n"
      exit 0
   fi
}


## Function: build_cert_cache --> one bulk tmsh call replaces two tmsh calls per domain (existence + expiration)
f5_build_cert_cache() {
   CERT_CACHE_OK="false"
   CERT_CACHE_FILE=$(umask 077 && mktemp)
   trap 'rm -f "${CERT_CACHE_FILE}"' EXIT
   if tmsh list sys crypto cert 2>/dev/null | awk '
         /^sys crypto cert / { name=$4; print "E\t" name; next }
         $1 == "expiration" { $1=""; sub(/^ /,""); print "X\t" name "\t" $0 }' > "${CERT_CACHE_FILE}" && [[ -s "${CERT_CACHE_FILE}" ]]
   then
      CERT_CACHE_OK="true"
      f5_process_errors "DEBUG (handler: cert cache) $(grep -c '^E' "${CERT_CACHE_FILE}") certificates cached\n"
   else
      f5_process_errors "DEBUG (handler: cert cache) bulk listing unavailable, using per-certificate lookups\n"
   fi
}

## Cached lookups fall back to a live tmsh call when the cache is unusable or the alias was changed during this run
f5_cert_exists() {
   local alias="${1}"
   if [[ "${CERT_CACHE_OK}" == "true" && -z "${CERT_RENEWED[$alias]:-}" ]]
   then
      awk -F'\t' -v a="${alias}" '$1 == "E" && $2 == a { f=1 } END { exit !f }' "${CERT_CACHE_FILE}"
   else
      [[ "$(tmsh list sys crypto cert "${alias}" 2>&1)" != "" ]]
   fi
}

f5_cert_expiration() {
   local alias="${1}" value=""
   if [[ "${CERT_CACHE_OK}" == "true" && -z "${CERT_RENEWED[$alias]:-}" ]]
   then
      value=$(awk -F'\t' -v a="${alias}" '$1 == "X" && $2 == a { print $3; exit }' "${CERT_CACHE_FILE}")
   fi
   if [[ -z "${value}" ]]
   then
      value=$(tmsh list sys crypto cert "${alias}" | grep expiration | awk '{$1=$1}1' | sed 's/expiration //')
   fi
   echo "${value}"
}


## Function: renewal_slot --> pace renewals in batches so mcpd/restjavad can recover between them
## Returns 1 when the per-run maximum is reached (the domain is picked up by the next run).
f5_renewal_slot() {
   local DOMAIN="${1}"
   if [[ "${MAX_RENEWALS_PER_RUN}" -gt 0 && "${RENEWALS_STARTED}" -ge "${MAX_RENEWALS_PER_RUN}" ]]
   then
      STAT_DEFERRED=$(( STAT_DEFERRED + 1 ))
      f5_process_errors "DEBUG: MAX_RENEWALS_PER_RUN (${MAX_RENEWALS_PER_RUN}) reached - deferring ${DOMAIN} to the next run\n"
      echo "    MAX_RENEWALS_PER_RUN (${MAX_RENEWALS_PER_RUN}) reached - deferring ${DOMAIN} to the next run." >> ${REPORT}
      return 1
   fi
   if [[ "${BATCH_SIZE}" -gt 0 && "${RENEWALS_STARTED}" -gt 0 && $(( RENEWALS_STARTED % BATCH_SIZE )) -eq 0 && "${BATCH_PAUSE}" -gt 0 ]]
   then
      f5_process_errors "INFO PROGRESS: batch of ${BATCH_SIZE} renewals completed - domains_checked=${STAT_DONE}/${STAT_TOTAL} renewals_started=${RENEWALS_STARTED} deferred=${STAT_DEFERRED} - pausing ${BATCH_PAUSE}s\n"
      sleep "${BATCH_PAUSE}"
   fi
   RENEWALS_STARTED=$(( RENEWALS_STARTED + 1 ))
   return 0
}


## Function: (handler) generate_new_cert_key
## This function triggers the ACME client directly, which then calls the configured hook script to assist 
## in auto-generating a new certificate and private key. The hook script then installs the cert/key if not
## present, or updates the existing cert/key via TMSH transaction.
f5_generate_new_cert_key() {
   local DOMAIN="${1}" COMMAND="${2}" ALIAS="${3}"
   f5_renewal_slot "${DOMAIN}" || return 0
   if [[ -z "$ALIAS" ]]; then ALIAS="${DOMAIN}"; fi
   f5_process_errors "DEBUG (handler function: f5_generate_new_cert_key)\n   DOMAIN=${DOMAIN}\n   COMMAND=${COMMAND}\n   ALIAS=${ALIAS}\n"

   ## Trigger ACME client. All BIG-IP certificate management is then handled by the hook script
   ## --alias is passed to the hook script through ${COMMAND}
   ##### cmd="${ACMEDIR}/dehydrated ${STANDARD_OPTIONS} -t ${ACME_METHOD} -c -g -d ${DOMAIN} $(echo ${COMMAND} | tr -d '"')"
   cmd="f5_process_dehydrated ${STANDARD_OPTIONS} ${TIMEOUT_OPTIONS} -t ${ACME_METHOD} -c -g -d ${DOMAIN} $(echo ${COMMAND} | tr -d '"')"
   CERT_RENEWED["${ALIAS}"]=1
   
   f5_process_errors "DEBUG (handler: ACME client command):\n$cmd\n"
   do=$(REPORT=${REPORT} eval $cmd 2>&1 | cat | sed 's/^/    /')
   f5_process_errors "DEBUG (handler: ACME client output):\n$do\n"
   [[ $do =~ "ERROR:" ]] && STAT_ERRORS=$(( STAT_ERRORS + 1 ))

   ## Catch connectivity errors
   if [[ $do =~ "ERROR: Problem connecting to server" ]]
   then
      f5_process_errors "PANIC: Connectivity error for (${DOMAIN}). Please verify configuration (${COMMAND}).\n\n"
      echo "    PANIC: Connectivity error for (${DOMAIN}). Please verify configuration (${COMMAND})." >> ${REPORT}
      continue
   elif [[ $do =~ "ERROR: Timed out waiting for processing of domain validation" || $do =~ "ERROR: Timed out waiting for processing of order" ]]
   then
      f5_process_errors "PANIC: Timed out waiting for the ACME server for (${DOMAIN}).\n\n"
      echo "    PANIC: Timed out waiting for the ACME server for (${DOMAIN})." >> ${REPORT}
      continue
   elif [[ $do =~ "ERROR: An error occurred" ]]
   then
      f5_process_errors "ERROR: An error occurred for (${DOMAIN}): ${do}.\n\n"
      echo "    ERROR: An error occurred for (${DOMAIN}): ${do}." >> ${REPORT}
      continue
   elif [[ $do =~ "ERROR: Challenge is invalid" ]]
   then
      f5_process_errors "ERROR: An error occurred for (${DOMAIN}): ${do}.\n\n"
      echo "    ERROR: An error occurred for (${DOMAIN}): ${do}." >> ${REPORT}
      continue
   fi
}


## Function: (handler) generate_cert_from_csr
## This function triggers a CSR creation via TMSH, collects and passes the CSR to the ACME client, then collects
## the renewed certificate and replaces the existing certificate via TMSH transaction.
f5_generate_cert_from_csr() {
   local DOMAIN="${1}" COMMAND="${2}" ALIAS="${3}"
   f5_renewal_slot "${DOMAIN}" || return 0
   if [[ -z "$ALIAS" ]]; then ALIAS="${DOMAIN}"; fi
   f5_process_errors "DEBUG (handler function: f5_generate_cert_from_csr)\n   DOMAIN=${DOMAIN}\n   COMMAND=${COMMAND}\n   ALIAS=${ALIAS}\n"

   ## Fetch existing subject-alternative-name (SAN) values from the certificate
   # certsan=$(tmsh list sys crypto cert ${ALIAS} | grep subject-alternative-name | awk '{$1=$1}1' | sed 's/subject-alternative-name//' | sed 's/IP Address:/IP:/')
   certsan=$(tmsh list sys crypto cert "${ALIAS}" | grep subject-alternative-name | awk '{$1=$1}1' | sed 's/subject-alternative-name//' | sed 's/IP Address:/IP:/')
   ## If certsan is empty, assign the domain/CN value
   if [ -z "$certsan" ]
   then
      certsan="DNS:${DOMAIN}"
   fi

   ## Commencing acme renewal process - first delete and recreate a csr for domain (check first to prevent ltm error log message if CSR doesn't exist)
   # csrexists=false && [[ "$(tmsh list sys crypto csr ${ALIAS} 2>&1)" =~ "${ALIAS}" ]] && csrexists=true
   csrexists=false && [[ "$(tmsh list sys crypto csr "${ALIAS}" 2>&1)" =~ "${ALIAS}" ]] && csrexists=true
   if ($csrexists)
   then
      # tmsh delete sys crypto csr ${ALIAS} > /dev/null 2>&1
      tmsh delete sys crypto csr "${ALIAS}" > /dev/null 2>&1
   fi
   # tmsh create sys crypto csr ${ALIAS} common-name ${DOMAIN} subject-alternative-name "${certsan}" key ${ALIAS}
   tmsh create sys crypto csr "${ALIAS}" common-name "${DOMAIN}" subject-alternative-name "${certsan}" key "${ALIAS}"
   
   ## Dump csr to cert.csr in DOMAIN subfolder
   # mkdir -p ${ACMEDIR}/certs/${ALIAS} 2>&1
   # tmsh list sys crypto csr ${ALIAS} |sed -n '/-----BEGIN CERTIFICATE REQUEST-----/,/-----END CERTIFICATE REQUEST-----/p' > ${ACMEDIR}/certs/${ALIAS}/cert.csr
   mkdir -p "${ACMEDIR}/certs/${ALIAS}" 2>&1
   tmsh list sys crypto csr "${ALIAS}" |sed -n '/-----BEGIN CERTIFICATE REQUEST-----/,/-----END CERTIFICATE REQUEST-----/p' > "${ACMEDIR}/certs/${ALIAS}/cert.csr"
   f5_process_errors "DEBUG (handler: csr):\n$(cat ${ACMEDIR}/certs/${ALIAS}/cert.csr | sed 's/^/   /')\n"

   ## Trigger ACME client and dump renewed cert to certs/{domain}/cert.pem
   ##### cmd="${ACMEDIR}/dehydrated ${STANDARD_OPTIONS} -t ${ACME_METHOD} -s ${ACMEDIR}/certs/${ALIAS}/cert.csr $(echo ${COMMAND} | tr -d '"')"
   cmd="f5_process_dehydrated ${STANDARD_OPTIONS} ${TIMEOUT_OPTIONS} -t ${ACME_METHOD} -s ${ACMEDIR}/certs/${ALIAS}/cert.csr $(echo ${COMMAND} | tr -d '"')"
   CERT_RENEWED["${ALIAS}"]=1

   f5_process_errors "DEBUG (handler: ACME client command):\n   $cmd\n"
   do=$(eval $cmd 2>&1 | cat | sed 's/^/    /')
   f5_process_errors "DEBUG (handler: ACME client output):\n$do\n"
   [[ $do =~ "ERROR:" ]] && STAT_ERRORS=$(( STAT_ERRORS + 1 ))

   ## Catch connectivity errors
   if [[ $do =~ "ERROR: Problem connecting to server" ]]
   then
      f5_process_errors "PANIC: Connectivity error for (${DOMAIN}). Please verify configuration (${COMMAND}).\n\n"
      echo "    PANIC: Connectivity error for (${DOMAIN}). Please verify configuration (${COMMAND})." >> ${REPORT}
      continue
   fi

   ## Catch and process returned certificate
   if [[ $do =~ "# CERT #" ]]
   then
      if [[ "${FULLCHAIN}" == "true" ]]
      then
         cat $do 2>&1 | sed -n '/-BEGIN CERTIFICATE-/,/-END CERTIFICATE-/p' | sed -E 's/^\s+//g' > ${ACMEDIR}/certs/${ALIAS}/cert.pem
      else
         cat $do 2>&1 | sed -n '/-BEGIN CERTIFICATE-/,/-END CERTIFICATE-/p;/-END CERTIFICATE-/q' | sed -E 's/^\s+//g' > ${ACMEDIR}/certs/${ALIAS}/cert.pem
      fi
   else
      f5_process_errors "ERROR: ACME client failure: $do\n"
      return
   fi

   ## Create transaction to update existing cert and key
   (echo create cli transaction
      # echo install sys crypto cert ${ALIAS} from-local-file ${ACMEDIR}/certs/${ALIAS}/cert.pem
      echo install sys crypto cert "${ALIAS}" from-local-file "${ACMEDIR}/certs/${ALIAS}/cert.pem"
      echo submit cli transaction
   ) | tmsh > /dev/null 2>&1
   f5_process_errors "DEBUG (handler: tmsh transaction) Installed certificate via tmsh transaction\n"
   echo "    Installed certificate via tmsh transaction." >> ${REPORT}

   # ## Clean up objects
   # tmsh delete sys crypto csr ${ALIAS}
   # rm -rf ${ACMEDIR}/certs/${ALIAS}
   tmsh delete sys crypto csr "${ALIAS}"
   [[ -n "${ALIAS}" ]] && rm -rf "${ACMEDIR}/certs/${ALIAS}"
   f5_process_errors "DEBUG (handler: cleanup) Cleaned up CSR and ${ALIAS} folder\n\n"
}


## Function: process_handler_config --> take dg config string as input and perform cert renewal processes
f5_process_handler_config() {

   ## Split input line into {DOMAIN} and {COMMAND} variables.
   IFS="=" read -r DOMAIN COMMAND <<< $1
   f5_process_errors "DEBUG START for ($DOMAIN) ==================>\n"
   
   ## Pull values from default or defined config file
   f5_process_config_file "$COMMAND"

   if [[ ( ! -z "$SINGLEDOMAIN" ) && ( ! "$SINGLEDOMAIN" == "$DOMAIN" ) ]]
   then
      ## Break out of function if SINGLEDOMAIN is specified and this pass is not for the matching domain
      continue
   else
      f5_process_errors "DEBUG (handler function: f5_process_handler_config)\n   --domain argument specified for ($DOMAIN).\n"
   fi

   STAT_DONE=$(( STAT_DONE + 1 ))
   echo "\n    Processing for domain: ${DOMAIN}" >> ${REPORT}


   ######################
   ### VALIDATION CHECKS
   ######################

   ## Validation check --> Defined DOMAIN should be syntactically correct
   DOMAIN=$(echo "$DOMAIN" | sed 's/\\\*/*/g')
   dom_regex='^(\*\.)?([a-zA-Z0-9](([a-zA-Z0-9-]){0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$'
   if [[ ! "$DOMAIN" =~ $dom_regex ]]
   then
      f5_process_errors "PANIC: Configuration entry ($DOMAIN) is incorrect. Skipping.\n"
      echo "    PANIC: Configuration entry ($DOMAIN) is incorrect. Skipping." >> ${REPORT}
      continue 
   fi

   ## Validation check: Does the config entry include a "--alias" option?
   if [[ "$COMMAND" =~ "--alias " ]]
   then
      ALIAS=$(echo "$COMMAND" | sed -E 's/.*(--alias+\s[^[:space:]]+).*/\1/g;s/"//g;s/--alias //g')
   else
      ALIAS="${DOMAIN}"
   fi

   ## Validation check: Does the config entry include a "--dnsalias" option?
   if [[ "$COMMAND" =~ "--dnsalias " ]]
   then
      DNSALIAS=$(echo "$COMMAND" | sed -E 's/.*(--dnsalias+\s[^[:space:]]+).*/\1/g;s/"//g;s/--dnsalias //g')
   else
      DNSALIAS=""
   fi

   ## Validation check: Does --ocsp exist without --issuer, and vice-versa?
   if [[ (("$COMMAND" =~ "--ocsp ") && !("$COMMAND" =~ "--issuer ")) || (("$COMMAND" =~ "--issuer ") && !("$COMMAND" =~ "--ocsp ")) ]]
   then
      f5_process_errors "PANIC: Configuration contains either an --ocsp option or --issuer option. Both are required when one is set."
      echo "    PANIC: Configuration contains either an --ocsp option or --issuer option. Both are required when one is set." >> ${REPORT}
      continue
   elif [[ (("$COMMAND" =~ "--ocsp ") && ("$COMMAND" =~ "--issuer ")) ]]
   then
      CERT_OCSP=$(echo "$COMMAND" | sed -E 's/.*(--ocsp+\s[^[:space:]]+).*/\1/g;s/"//g;s/--ocsp //g')
      CERT_ISSUER=$(echo "$COMMAND" | sed -E 's/.*(--issuer+\s[^[:space:]]+).*/\1/g;s/"//g;s/--issuer //g')

      ## Remove --issuer and --ocsp from COMMAND
      COMMAND=$(echo $COMMAND | sed -E 's/(.*)--ocsp+\s[^[:space:]]+(.*)/\1\2/g;s/(.*)--issuer+\s[^[:space:]]+(.*)/\1\2/g;s/[[:space:]]+/ /g')

      ## Now check if either ocsp config object or issuer certificate are missing
      ocspexists=true && [[ "$(tmsh list sys crypto cert-validator ocsp ${CERT_OCSP} 2>&1)" =~ "was not found" ]] && ocspexists=false
      issuerexists=true && [[ "$(tmsh list sys crypto cert ${CERT_ISSUER} 2>&1)" == "" ]] && issuerexists=false

      if [[ "$ocspexists" == "false" ]]
      then
         f5_process_errors "PANIC: Configuration contains --ocsp option that points to an OCSP object that does not exist."
         echo "    PANIC: Configuration contains --ocsp option that points to an OCSP object that does not exist." >> ${REPORT}
         continue
      fi

      if [[ "$issuerexists" == "false" ]]
      then
         f5_process_errors "PANIC: Configuration contains --issuer option that points to a certificate that does not exist."
         echo "    PANIC: Configuration contains --issuer option that points to a certificate that does not exist." >> ${REPORT}
         continue
      fi
   fi

   ## Validation check: Config entry must include "--ca" option
   if [[ ! "$COMMAND" =~ "--ca " ]]
   then
      f5_process_errors "PANIC: Configuration entry for ($DOMAIN) must include a \"--ca\" option. Skipping.\n"
      echo "    PANIC: Configuration entry for ($DOMAIN) must include a \"--ca\" option. Skipping." >> ${REPORT}
      continue 
   fi

   ## Validation check: Defined provider should be registered
   if [[ "$(f5_process_check_registered "$COMMAND")" == "notfound" ]]
   then
      REC_ACCOUNTDIR=$(f5_record_accountdir "$COMMAND")
      ## No account dir (the --config file is missing): already reported by the config PANIC above, skip silently
      ## (return, not continue: continue inside a function does not reach the caller's loop on newer bash (5.3))
      [[ -z "${REC_ACCOUNTDIR}" ]] && return 0
      ## ${ACMEDIR}/accounts_<id> (customer account, registered once with --register-account): never auto-register in a
      ## run. Every other account dir (default, or e.g. an upstream EAB-in-config dir) keeps auto-registering as before.
      REC_ID="${REC_ACCOUNTDIR#"${ACMEDIR}"/accounts_}"
      if [[ "${REC_ID}" != "${REC_ACCOUNTDIR}" && -n "${REC_ID}" && "${REC_ID}" != */* ]]
      then
         REC_CA=$(echo "$COMMAND" | sed -E 's/.*(--ca+\s[^[:space:]]+).*/\1/g;s/"//g;s/--ca //g')
         f5_process_errors "PANIC: Account for (${DOMAIN}) not registered in ${REC_ACCOUNTDIR}. Skipping. Run: f5acmehandler.sh --register-account ${REC_ID} --ca ${REC_CA}\n"
         echo "    PANIC: Account for (${DOMAIN}) not registered in ${REC_ACCOUNTDIR}. Skipping. Run: f5acmehandler.sh --register-account ${REC_ID} --ca ${REC_CA}" >> "${REPORT}"
         return 0
      fi

      f5_process_errors "DEBUG: Defined ACME provider not registered. Registering.\n"
      echo "    Defined ACME provider not registered. Registering." >> ${REPORT}

      ## Extract --ca and --config values
      COMMAND_CA=$(echo "$COMMAND" | sed -E 's/.*(--ca+\s[^[:space:]]+).*/\1/g;s/"//g')
      if [[ "$COMMAND" =~ "--config " ]]; then COMMAND_CONFIG=$(echo "$COMMAND" | sed -E 's/.*(--config+\s[^[:space:]]+).*/\1/g;s/"//g'); else COMMAND_CONFIG=""; fi
      
      ## Handling registration
      ##### cmd="${ACMEDIR}/dehydrated --register --accept-terms ${COMMAND_CA} ${COMMAND_CONFIG}"
      cmd="f5_process_dehydrated --register --accept-terms ${COMMAND_CA} ${COMMAND_CONFIG}"

      do=$(eval $cmd 2>&1 | cat | sed 's/^/   /')
      f5_process_errors "DEBUG (handler: ACME provider registration):\n$do\n"
   fi


   ## Start logging
   f5_process_errors "DEBUG (handler function: f5_process_handler_config)\n   VAR: DOMAIN=${DOMAIN}\n   VAR: COMMAND=${COMMAND}\n"

   ## Which account and directory this record uses (ids and URL only: never keys or EAB values)
   _sel_dir=$(f5_record_accountdir "${COMMAND}"); _sel_id="${_sel_dir#"${ACMEDIR}"/accounts_}"
   [[ "${_sel_id}" == "${_sel_dir}" || -z "${_sel_id}" || "${_sel_id}" == */* ]] && _sel_id="default"
   _sel_ca=$(echo "${COMMAND}" | sed -E 's/.*(--ca+\s[^[:space:]]+).*/\1/g;s/"//g;s/--ca //g')
   f5_process_errors "DEBUG: ACME account selection for (${DOMAIN}): account=${_sel_id} directory=${_sel_ca}\n"

   ## Error test: check if cert exists in BIG-IP config
   certexists=true; f5_cert_exists "${ALIAS}" || certexists=false

   if [[ "$ALWAYS_GENERATE_KEY" == "true" ]]
   then
      ## If ALWAYS_GENERATE_KEYS is true, call the f5_generate_new_cert_key function, else call f5_generate_cert_from_csr
      if [[ "$certexists" == "false" ]]
      then
         ## Certificate does not exist
         f5_process_errors "DEBUG: ALWAYS_GENERATE_KEY is true and certificate does not exist --> call f5_generate_new_cert_key.\n"
         echo "    ALWAYS_GENERATE_KEY is true and certificate does not exist. Generating a new cert and key." >> ${REPORT}
         HASCHANGED="true"
         f5_generate_new_cert_key "$DOMAIN" "$COMMAND" "$ALIAS"
      
      elif [[ "$certexists" == "true" && "$CHECK_REVOCATION" == "true" && "$(f5_process_revocation_check "${ALIAS}")" == "revoked" ]]
      then
         ## Certificate exists, but CHECK_REVOCATION is enabled and certificate is revoked
         f5_process_errors "DEBUG: ALWAYS_GENERATE_KEY is true, certificate exists, CHECK_REVOCATION is on, and revocation check found (${DOMAIN}) is revoked -- Fetching new certificate and key"
         echo "    ALWAYS_GENERATE_KEY is true, certificate exists, CHECK_REVOCATION is on, and revocation check found (${DOMAIN}) is revoked -- Fetching new certificate and key." >> ${REPORT}
         HASCHANGED="true"
         f5_generate_new_cert_key "$DOMAIN" "$COMMAND" "$ALIAS"
      
      else
         ## Certificate exists and is not expired. Check for FORCERENEW and collect today's date and certificate expiration date
         if [[ ! "${FORCERENEW}" == "yes" ]]
         then
            date_cert=$(f5_cert_expiration "${ALIAS}")
            date_cert=$(date -d "$date_cert" "+%Y%m%d")
            date_today=$(date +"%Y%m%d")
            date_test=$(( ($(date -d "$date_cert" +%s) - $(date -d "$date_today" +%s)) / 86400 ))
            f5_process_errors "DEBUG (handler: dates)\n   date_cert=$date_cert\n   date_today=$date_today\n   date_test=$date_test\n"
         else
            date_test=0
            f5_process_errors "DEBUG (handler: dates)\n   --force argument specified, forcing renewal\n"
         fi

         ## If certificate is past the threshold window, initiate renewal
         if [ $THRESHOLD -ge $date_test ]
         then
            f5_process_errors "DEBUG: ALWAYS_GENERATE_KEY is true, certificate exists, and THRESHOLD ($THRESHOLD) -ge date_test ($date_test) - Starting renewal process for ${DOMAIN}\n"
            echo "    ALWAYS_GENERATE_KEY is true, certificate exists, and THRESHOLD ($THRESHOLD) -ge date_test ($date_test) - Starting renewal process for ${DOMAIN}" >> ${REPORT}
            HASCHANGED="true"
            f5_generate_new_cert_key "$DOMAIN" "$COMMAND" "$ALIAS"
         else
            f5_process_errors "DEBUG: ALWAYS_GENERATE_KEY is true, certificate exists, and bypassing renewal process for ${DOMAIN} - Certificate within threshold\n"
            echo "    ALWAYS_GENERATE_KEY is true, certificate exists, and bypassing renewal process for ${DOMAIN} - Certificate within threshold" >> ${REPORT}
            STAT_SKIPPED=$(( STAT_SKIPPED + 1 ))
         fi
      fi
   
   else
      ## If ALWAYS_GENERATE_KEYS is false, call the f5_generate_cert_from_csr function
      if [[ "$certexists" == "false" ]]
      then
         ## Certificate does not exist
         f5_process_errors "DEBUG: ALWAYS_GENERATE_KEY is false and certificate does not exist --> call f5_generate_cert_from_csr.\n"
         echo "    ALWAYS_GENERATE_KEY is false and certificate does not exist. Generating a new cert and key." >> ${REPORT}
         HASCHANGED="true"
         #f5_generate_cert_from_csr "$DOMAIN" "$COMMAND" "$ALIAS"
         f5_generate_new_cert_key "$DOMAIN" "$COMMAND" "$ALIAS"
      
      elif [[ "$certexists" == "true" && "$CHECK_REVOCATION" == "true" && "$(f5_process_revocation_check "${DOMAIN}")" == "revoked" ]]
      then
         ## Certificate exists, but CHECK_REVOCATION is enabled and certificate is revoked
         f5_process_errors "DEBUG: ALWAYS_GENERATE_KEY is false, certificate exists, CHECK_REVOCATION is on, and revocation check found (${DOMAIN}) is revoked -- Fetching new certificate"
         echo "    ALWAYS_GENERATE_KEY is false, certificate exists, CHECK_REVOCATION is on, and revocation check found (${DOMAIN}) is revoked -- Fetching new certificate." >> ${REPORT}
         HASCHANGED="true"
         f5_generate_cert_from_csr "$DOMAIN" "$COMMAND" "$ALIAS"
      
      else
         ## Certificate exists and is not expired. Check for FORCERENEW and collect today's date and certificate expiration date
         if [[ ! "${FORCERENEW}" == "yes" ]]
         then
            date_cert=$(f5_cert_expiration "${ALIAS}")
            date_cert=$(date -d "$date_cert" "+%Y%m%d")
            date_today=$(date +"%Y%m%d")
            date_test=$(( ($(date -d "$date_cert" +%s) - $(date -d "$date_today" +%s)) / 86400 ))
            f5_process_errors "DEBUG (handler: dates)\n   date_cert=$date_cert\n   date_today=$date_today\n   date_test=$date_test\n"
         else
            date_test=0
            f5_process_errors "DEBUG (handler: dates)\n   --force argument specified, forcing renewal\n"
         fi

         ## If certificate is past the threshold window, initiate renewal
         if [ $THRESHOLD -ge $date_test ]
         then
            f5_process_errors "DEBUG: ALWAYS_GENERATE_KEY is false, certificate exists, and THRESHOLD ($THRESHOLD) -ge date_test ($date_test) - Starting renewal process for ${DOMAIN}\n"
            echo "    ALWAYS_GENERATE_KEY is false, certificate exists, and THRESHOLD ($THRESHOLD) -ge date_test ($date_test) - Starting renewal process for ${DOMAIN}" >> ${REPORT}
            HASCHANGED="true"
            f5_generate_cert_from_csr "$DOMAIN" "$COMMAND" "$ALIAS"
         else
            f5_process_errors "DEBUG: ALWAYS_GENERATE_KEY is false, certificate exists, and bypassing renewal process for ${DOMAIN} - Certificate within threshold\n"
            echo "    ALWAYS_GENERATE_KEY is false, certificate exists, and bypassing renewal process for ${DOMAIN} - Certificate within threshold" >> ${REPORT}
            STAT_SKIPPED=$(( STAT_SKIPPED + 1 ))
         fi
      fi
   fi
}


## Function: account_hash --> account folder name for a CA url, identical to dehydrated's CAHASH (echo adds the trailing newline that dehydrated hashes too)
f5_account_hash() {
   echo "${1}" | openssl base64 -e | tr -d '\n\r' | sed -e 's:=*$::g' -e 'y:+/:-_:'
}

## Function: record_accountdir --> account folder dehydrated uses for a record: ACCOUNTDIR from its --config file, else
## dirname(config)/accounts, else ${ACMEDIR}/accounts. Empty when the --config file does not exist.
f5_record_accountdir() {
   local INCOMMAND="${1}" cfg
   if [[ "$INCOMMAND" =~ "--config " ]]
   then
      cfg=$(echo "$INCOMMAND" | sed -E 's/.*(--config+\s[^[:space:]]+).*/\1/g;s/"//g;s/--config //g')
      [[ -f "$cfg" ]] || return 0
      # shellcheck disable=SC1090
      ( BASEDIR="$(dirname "$cfg")"; ACCOUNTDIR=; . "$cfg" >/dev/null 2>&1; echo "${ACCOUNTDIR:-${BASEDIR}/accounts}" )
   else
      echo "${ACMEDIR}/accounts"
   fi
}

## Function: process_check_registered --> tests for local registration (honors ACCOUNTDIR from a record's --config file)
## Registered = account_key.pem exists: dehydrated creates the hash folder on every call and leaves it after a failed
## registration. -f follows dehydrated's OLDCA symlink, so the LE v01->v02 account reuse keeps working.
f5_process_check_registered() {
   local INCOMMAND="${1}" ca accountdir
   ca=$(echo "$INCOMMAND" | sed -E 's/.*(--ca+\s[^[:space:]]+).*/\1/g;s/"//g;s/--ca //g')
   accountdir=$(f5_record_accountdir "$INCOMMAND")
   if [[ -n "${accountdir}" && -f "${accountdir}/$(f5_account_hash "$ca")/account_key.pem" ]]
   then
      echo "found"
   else
      echo "notfound"
   fi
}


## Function: account_dirs --> relative paths of all account folders in ACMEDIR (default ./accounts plus per-config ./accounts_*), sorted, for tar and checksum
f5_account_dirs() {
   local d
   for d in "${ACMEDIR}"/accounts "${ACMEDIR}"/accounts_*
   do
      [[ -d "$d" ]] && echo "./$(basename "$d")"
   done | LC_ALL=C sort
}

## Function: account_checksum --> md5 over all files in all account folders (identical to the previous hardcoded form when only ./accounts exists)
f5_account_checksum() {
   local d dirs=()
   while read -r d
   do
      dirs+=("${ACMEDIR}/${d#./}")
   done < <(f5_account_dirs)
   [[ ${#dirs[@]} -eq 0 ]] && dirs=("${ACMEDIR}/accounts")
   find "${dirs[@]}" -type f \( -path "*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}'
}

## Function: process_get_configs --> pulls configs from iFile central store into local folder
f5_process_get_configs() {
   ## Only run this on HA systems
   ISHA=$(tmsh show cm sync-status | grep Standalone | wc -l)
   if [[ "${ISHA}" = "0" || "${SAVECONFIG}" == "yes" ]]
   then
      ## ACCOUNTS STATE DATA 
      ## Test if the iFile exists (f5_acme_state) and pull into local folder if it does
      ifileexists=true && [[ "$(tmsh list sys file ifile f5_acme_account_state 2>&1)" =~ "was not found" ]] && ifileexists=false
      if ($ifileexists)
      then
         # cat $(tmsh list sys file ifile f5_acme_account_state -hidden | grep cache-path | sed -E 's/^\s+cache-path\s//') | base64 -d | tar xz
         _ifile_data=$(cat $(tmsh list sys file ifile f5_acme_account_state -hidden | grep cache-path | sed -E 's/^\s+cache-path\s//'))
         if echo "$_ifile_data" | base64 -d | tar tz | grep -qE '(^|/)\.\.(/|$)'; then
             f5_process_errors "PANIC: Malicious path detected in account state archive"
             return 1
         fi
         echo "$_ifile_data" | base64 -d | tar xz
         ACCTSTATEEXISTS="yes"
         f5_process_errors "DEBUG Pulling acme account state information from iFile central storage\n"
      else
         ACCTSTATEEXISTS="no"
         f5_process_errors "DEBUG No iFile central account store found - New state data will need to be created locally\n"
      fi

      ## DNSAPI STATE DATA 
      ## Test if the iFile exists (f5_acme_state) and pull into local folder if it does
      ifileexists=true && [[ "$(tmsh list sys file ifile f5_acme_dnsapi_state 2>&1)" =~ "was not found" ]] && ifileexists=false
      if ($ifileexists)
      then
         # cat $(tmsh list sys file ifile f5_acme_dnsapi_state -hidden | grep cache-path | sed -E 's/^\s+cache-path\s//') | base64 -d | tar xz
         _ifile_data=$(cat $(tmsh list sys file ifile f5_acme_dnsapi_state -hidden | grep cache-path | sed -E 's/^\s+cache-path\s//'))
         if echo "$_ifile_data" | base64 -d | tar tz | grep -qE '(^|/)\.\.(/|$)'; then
             f5_process_errors "PANIC: Malicious path detected in dnsapi state archive"
             return 1
         fi
         echo "$_ifile_data" | base64 -d | tar xz
         DNSAPISTATEEXISTS="yes"
         f5_process_errors "DEBUG Pulling acme dnsapi state information from iFile central storage\n"
      else
         DNSAPISTATEEXISTS="no"
         f5_process_errors "DEBUG No iFile central dnsapi store found - New state data will need to be created locally\n"
      fi
      
      ## Generate checksum on accounts state file (accounts folder)
      # STARTSUM=$(find -type f \( -path "./accounts/*" -o -name "config*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
      # ACCTSTARTSUM=$(find -type f \( -path "./accounts/*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
      ACCTSTARTSUM=$(f5_account_checksum)
      
      ## Generate checksum on config state files (config* files)
      # CONFSTARTSUM=$(find -type f \( -name "config*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
      CONFSTARTSUM=$(find "${ACMEDIR}" -type f \( -name "config*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')

      ## Generate checksum on dnsapi state file (dnsapi folder)
      # STARTSUM=$(find -type f \( -path "./dnsapi/*" -o -name "config*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
      # DNSAPISTARTSUM=$(find -type f \( -path "./dnsapi/*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
      DNSAPISTARTSUM=$(find "${ACMEDIR}/dnsapi" -type f \( -path "*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')


      ## CONFIGS STATE DATA 
      ## Process config files only if --save is specified
      if [[ "${LOCALCONFIG}" == "yes" ]]
      then
         ## LOCALCONFIG enabled - do not get config state from central store
         f5_process_errors "DEBUG LOCALCONFIG enabled - working from local config data\n"
      else
         ## LOCALCONFIG not enabled - get the config state from central store
         ## Test if the iFile exists (f5_acme_state) and pull into local folder if it does
         confifileexists=true && [[ "$(tmsh list sys file ifile f5_acme_config_state 2>&1)" =~ "was not found" ]] && confifileexists=false
         if ($confifileexists)
         then
            # cat $(tmsh list sys file ifile f5_acme_config_state -hidden | grep cache-path | sed -E 's/^\s+cache-path\s//') | base64 -d | tar xz
            _ifile_data=$(cat $(tmsh list sys file ifile f5_acme_config_state -hidden | grep cache-path | sed -E 's/^\s+cache-path\s//'))
            if echo "$_ifile_data" | base64 -d | tar tz | grep -qE '(^|/)\.\.(/|$)'; then
                f5_process_errors "PANIC: Malicious path detected in config state archive"
                return 1
            fi
            echo "$_ifile_data" | base64 -d | tar xz
            CONFSTATEEXISTS="yes"
            f5_process_errors "DEBUG Pulling acme config state information from iFile central storage\n"
         else
            CONFSTATEEXISTS="no"
            f5_process_errors "DEBUG No iFile central config store found - New state data will need to be created locally\n"
         fi
      fi
   fi
}


## Function: process_put_configs --> pushes local configs to iFile central store
f5_process_put_configs() {
   ## Only run this on HA systems
   if [[ "${ISHA}" = "0" || "${SAVECONFIG}" == "yes" ]]
   then
      ## ACCOUNTS STATE DATA 
      ## Generate checksum on state files (accounts folder)
      # ENDSUM=$(find -type f \( -path "./accounts/*" -o -name "config*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
      # ACCTENDSUM=$(find -type f \( -path "./accounts/*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
      ACCTENDSUM=$(f5_account_checksum)

      ## Generate checksum on state files (config files)
      # CONFENDSUM=$(find -type f \( -name "config*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')
      CONFENDSUM=$(find "${ACMEDIR}" -type f \( -name "config*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')

      ## Generate checksum on state files (dnsapi folder)
      DNSAPIENDSUM=$(find "${ACMEDIR}/dnsapi" -type f \( -path "*" \) -exec md5sum {} \; | sort -k 2 | md5sum | awk -F" " '{print $1}')


      ## STARTSUM/ENDSUM inequality indicates that changes were made - push state changes to iFile store
      ## ACCOUNTS STATE DATA
      if [[ "$ACCTSTARTSUM" != "$ACCTENDSUM" || "$ACCTSTATEEXISTS" == "no" ]]
      then
         f5_process_errors "DEBUG START/END account checksums are different or iFile state is missing - pushing account state data to iFile central store\n"

         ## Update HASCHANGED flag
         HASCHANGED="true"

         ## First compress and base64-encode the accounts folder and config files
         # tar -czf - accounts/ config* | base64 -w 0 > data.b64
         cd "${ACMEDIR}"
         mapfile -t _acctdirs < <(f5_account_dirs)
         tar -czf - "${_acctdirs[@]}" | base64 -w 0 > "${ACMEDIR}/accounts.b64"

         ## Test if the iFile exists (f5_acme_account_state)
         ifileexists=true && [[ "$(tmsh list sys file ifile f5_acme_account_state 2>&1)" =~ "was not found" ]] && ifileexists=false
         if ($ifileexists)
         then
            ## iFile exists - update iFile and delete local file
            tmsh modify sys file ifile f5_acme_account_state source-path "file://${ACMEDIR}/accounts.b64"
            rm -f accounts.b64
         else
            ## iFile doesn't exist - create iFile and delete local file
            tmsh create sys file ifile f5_acme_account_state source-path "file://${ACMEDIR}/accounts.b64"
            rm -f accounts.b64
         fi 
      else
         f5_process_errors "DEBUG START/END account checksums detects no changes - not pushing account state data to iFile central store\n"
      fi


      ## CONFIGS STATE DATA
      if [[ "$CONFSTARTSUM" != "$CONFENDSUM" || "$CONFSTATEEXISTS" == "no" ]]
      then
         f5_process_errors "DEBUG START/END config checksums are different or iFile state is missing - pushing config state data to iFile central store\n"

         ## Update HASCHANGED flag
         HASCHANGED="true"

         ## First compress and base64-encode the accounts folder and config files
         # tar -czf - accounts/ config* | base64 -w 0 > data.b64
         cd "${ACMEDIR}"
         tar -czf - ./config* | base64 -w 0 > "${ACMEDIR}/configs.b64"

         ## Test if the iFile exists (f5_acme_config_state)
         confifileexists=true && [[ "$(tmsh list sys file ifile f5_acme_config_state 2>&1)" =~ "was not found" ]] && confifileexists=false
         if ($confifileexists)
         then
            ## iFile exists - update iFile and delete local file
            tmsh modify sys file ifile f5_acme_config_state source-path "file://${ACMEDIR}/configs.b64"
            rm -f configs.b64
         else
            ## iFile doesn't exist - create iFile and delete local file
            tmsh create sys file ifile f5_acme_config_state source-path "file://${ACMEDIR}/configs.b64"
            rm -f configs.b64
         fi
      else
         f5_process_errors "DEBUG START/END config checksums detects no changes - not pushing config state data to iFile central store\n"
      fi

      if [[ "$HASCHANGED" == "true" && "$FORCE_SYNC" == "true" ]]
      then
         ## The config has changed and FORCE_SYNC is set to true - force an HA sync
         f5_process_errors "DEBUG START/END config checksums are different and FORCE_SYNC is set to true - forcing an HA sync operation\n"
         tmsh run /cm config-sync to-group ${DEVICE_GROUP}
         tmsh run /cm config-sync from-group ${DEVICE_GROUP}
      fi


      ## DNSAPI STATE DATA
      if [[ "$DNSAPISTARTSUM" != "$DNSAPIENDSUM" || "$DNSAPISTATEEXISTS" == "no" ]]
      then
         f5_process_errors "DEBUG START/END dnsapi checksums are different or iFile state is missing - pushing dnsapi state data to iFile central store\n"

         ## Update HASCHANGED flag
         HASCHANGED="true"

         ## First compress and base64-encode the dnsapi folder and config files
         # tar -czf - dnsapi/ config* | base64 -w 0 > data.b64
         cd "${ACMEDIR}"
         tar -czf - "./dnsapi/" | base64 -w 0 > "${ACMEDIR}/dnsapi.b64"

         ## Test if the iFile exists (f5_acme_dnsapi_state)
         ifileexists=true && [[ "$(tmsh list sys file ifile f5_acme_dnsapi_state 2>&1)" =~ "was not found" ]] && ifileexists=false
         if ($ifileexists)
         then
            ## iFile exists - update iFile and delete local file
            tmsh modify sys file ifile f5_acme_dnsapi_state source-path "file://${ACMEDIR}/dnsapi.b64"
            rm -f dnsapi.b64
         else
            ## iFile doesn't exist - create iFile and delete local file
            tmsh create sys file ifile f5_acme_dnsapi_state source-path "file://${ACMEDIR}/dnsapi.b64"
            rm -f dnsapi.b64
         fi 
      else
         f5_process_errors "DEBUG START/END dnsapi checksums detects no changes - not pushing dnsapi state data to iFile central store\n"
      fi
   fi
}


## Function: process_revocation_check --> consume BIG-IP certificate object name as input and attempt to perform a direct OCSP revocation check
f5_process_revocation_check() {
   ## Fetch PEM certificate from BIG-IP, separate into cert and chain, and get OCSP URI
   local INCERT="${1}"
   FULLCHAIN=$(cat $(tmsh list sys file ssl-cert "$INCERT" all-properties -hidden | grep cache-path | sed -E 's/^\s+cache-path\s//') | sed -n '/-BEGIN CERTIFICATE-/,/-END CERTIFICATE-/p')
   CERT="${FULLCHAIN%%-----END CERTIFICATE-----*}-----END CERTIFICATE-----"
   CHAIN=$(echo -e "${FULLCHAIN#*-----END CERTIFICATE-----}" | sed '/./,$!d')
   OCSPURL=$(echo "$CERT" | openssl x509 -noout -ocsp_uri)

   ## If CERT, CHAIN, and OCSPURL are not empty, attempt to perform OCSP check and return "revoked", "notrevoked", or "unavailable"
   if [[ ! -z "${CERT:-}" && ! -z "${CHAIN:-}" && ! -z "${OCSPURL:-}" ]]
   then
      ## Get hostname from OCSP URI
      OCSPHOST=$(echo $OCSPURL | sed -E 's/^https?:\/\/([^:|\/]+)[:\/]?.*/\1/')
      
      ## Perform revocation check
      revstate=$(openssl ocsp -issuer <(echo "$CHAIN") -cert <(echo "$CERT") -url "${OCSPURL}" -header "HOST" "${OCSPHOST}" -noverify)
      
      ## Test for "revoked" in response
      if [[ "$revstate" =~ "revoked" ]]
      then
         echo "revoked"
      else
         echo "notrevoked"
      fi
   else
      ## Either there's no chain (issuer) for this cert, or no defined OCSP URI --> exit with 'none'
      echo "unavailable"
   fi
   
}


## Function: process_listaccounts --> loop through the accounts folder and print the encoded and decoded values for each registered account
f5_process_listaccounts() {
   printf "
The following ACME providers are registered:

"
   local dir dirname acct acct_tmp
   while read -r dir
   do
      dirname="${dir#./}"
      for acct in "${ACMEDIR}/${dirname}"/*
      do
         [[ -d "$acct" ]] || continue
         acct_tmp="${acct##*/}"
         printf "   PROVIDER: %s
" "$(f5_process_base64_decode "$acct_tmp")"
         [[ "$dirname" != "accounts" ]] && printf "   ACCOUNT: %s
" "$dirname"
         printf "   LOCATION: %s/%s/%s

" "${ACMEDIR}" "${dirname}" "$acct_tmp"
      done
   done < <(f5_account_dirs)
}


## Function: register_cleanup --> shred (or remove) the temporary EAB config file; safe to call more than once
F5_REG_TMP=""
f5_register_cleanup() {
   if [[ -n "${F5_REG_TMP}" && -e "${F5_REG_TMP}" ]]
   then
      if command -v shred >/dev/null 2>&1
      then
         shred -u "${F5_REG_TMP}" 2>/dev/null || rm -f "${F5_REG_TMP}"
      else
         rm -f "${F5_REG_TMP}"
      fi
   fi
   F5_REG_TMP=""
}

## Function: register_abort --> signal trap during registration: shred the temp file, drop the run report, exit with <code>
f5_register_abort() {
   f5_register_cleanup
   if [[ -n "${REPORT:-}" && -f "${REPORT}" ]]; then rm -f "${REPORT}"; fi
   exit "${1}"
}

## Function: ifile_contains --> true when the (base64 tar.gz) iFile <name> lists <relative path>, with or without leading ./
f5_ifile_contains() {
   local name="${1}" rel="${2#./}" path list
   path=$(tmsh list sys file ifile "${name}" -hidden 2>/dev/null | grep cache-path | sed -E 's/^\s+cache-path\s//')
   [[ -n "${path}" && -f "${path}" ]] || return 1
   list=$(base64 -d < "${path}" 2>/dev/null | tar tz 2>/dev/null)
   grep -qxF -e "${rel}" -e "./${rel}" <<< "${list}"
}

## Function: register_check_config --> config_<id> must exist and set ACCOUNTDIR to ${ACMEDIR}/accounts_<id> (absolute,
## inside ACMEDIR so the account is part of the iFile account state). Sourced in a subshell, BASEDIR as dehydrated sets it.
f5_register_check_config() {
   local ID="${1}" cfg="${ACMEDIR}/config_${1}" accountdir
   if [[ ! -f "${cfg}" ]]
   then
      echo "ERROR: ${cfg} does not exist. Create config_${ID} first (copy of config, ACCOUNTDIR=${ACMEDIR}/accounts_${ID}, no EAB)." >&2
      return 1
   fi
   if grep -qE '^[[:space:]]*(export[[:space:]]+)?EAB_' "${cfg}"
   then
      echo "ERROR: ${cfg} sets EAB_KID/EAB_HMAC_KEY. Remove those lines: --register-account prompts for the EAB values." >&2
      return 1
   fi
   # shellcheck disable=SC1090
   accountdir=$( ( BASEDIR="$(dirname "${cfg}")"; ACCOUNTDIR=; . "${cfg}" >/dev/null 2>&1; echo "${ACCOUNTDIR}" ) )
   if [[ "${accountdir}" != "${ACMEDIR}/accounts_${ID}" ]]
   then
      echo "ERROR: ACCOUNTDIR in ${cfg} must be the absolute path ${ACMEDIR}/accounts_${ID} (found: '${accountdir}')." >&2
      return 1
   fi
   return 0
}

## Function: process_register_account --> one-time EAB registration of a customer account (--register-account <id> --ca <url>)
## EAB_KID/EAB_HMAC_KEY are read from the terminal and only ever written to a 0600 temp file in /dev/shm that is passed to
## dehydrated with --config and shredded afterwards (also on failure and on INT/TERM/HUP). They are never passed as an
## argument, exported, logged or echoed. On success the account state is pushed to iFile f5_acme_account_state at once.
## Test hooks, honoured only when F5_ACME_SOURCE_ONLY is set (the tests); production always uses /dev/shm and /dev/tty:
## F5_ACME_SHM_DIR replaces /dev/shm; F5_ACME_TTY replaces /dev/tty and skips the "stdin must be a terminal" check so
## tests can feed the prompts from a file.
f5_process_register_account() {
   local ID="${1}" CA="${2}" hash keyfile regfile shmdir tty rc
   local kid="" hmac=""
   local id_regex='^[a-z0-9][a-z0-9-]{0,62}$'
   local ca_regex='^https://[^[:space:]"'"'"';`$\\]+$'
   local eab_regex='^[A-Za-z0-9._~+/=-]+$'

   ## Never trace this function: xtrace would print the EAB values
   case "$-" in *x*) set +x; echo "NOTE: xtrace disabled for --register-account." >&2 ;; esac

   ## Validate everything before touching disk or tmsh
   if [[ ! "${ID}" =~ ${id_regex} ]]
   then
      echo "ERROR: invalid account id. Use lowercase letters, digits and '-' (max 63, not starting with '-')." >&2
      return 1
   fi
   if [[ ! "${CA}" =~ ${ca_regex} ]]
   then
      echo "ERROR: invalid --ca value. Expected an https:// ACME directory URL without spaces, quotes or ';'." >&2
      return 1
   fi
   f5_register_check_config "${ID}" || return 1

   tty="/dev/tty"; shmdir="/dev/shm"
   if [[ -n "${F5_ACME_SOURCE_ONLY:-}" ]]
   then
      tty="${F5_ACME_TTY:-/dev/tty}"
      shmdir="${F5_ACME_SHM_DIR:-/dev/shm}"
   fi
   if [[ "${tty}" == "/dev/tty" ]] && { [[ ! -t 0 ]] || ! { : < /dev/tty; } 2>/dev/null; }
   then
      echo "ERROR: --register-account requires an interactive terminal (EAB values are prompted, never passed as arguments)." >&2
      return 1
   fi
   if [[ ! -d "${shmdir}" || ! -w "${shmdir}" ]]
   then
      echo "ERROR: ${shmdir} is not a writable directory (tmpfs is required for the temporary EAB file)." >&2
      return 1
   fi

   ## Only on the ACTIVE unit (same test as a regular run), and never concurrently with a run
   if [[ "$(tmsh show cm failover-status | grep -c ACTIVE)" != "1" ]]
   then
      echo "ERROR: this BIG-IP is not ACTIVE. Register accounts on the ACTIVE unit only." >&2
      return 1
   fi
   exec 9>"${HANDLER_LOCKFILE}" || { echo "ERROR: cannot open lock file ${HANDLER_LOCKFILE}" >&2; return 1; }
   if ! flock -n 9
   then
      echo "ERROR: another f5acmehandler run is in progress. Try again later." >&2
      return 1
   fi

   ## Pull the central state first (same as a run with --save), so the push afterwards does not drop accounts
   f5_load_run_settings
   SAVECONFIG="yes"
   cd "${ACMEDIR}" || return 1
   if ! f5_process_get_configs
   then
      echo "ERROR: could not read the iFile state. Nothing registered." >&2
      return 1
   fi
   f5_register_check_config "${ID}" || return 1

   hash=$(f5_account_hash "${CA}")
   keyfile="${ACMEDIR}/accounts_${ID}/${hash}/account_key.pem"
   regfile="${ACMEDIR}/accounts_${ID}/${hash}/registration_info.json"
   if [[ -f "${keyfile}" && -f "${regfile}" ]]
   then
      echo "ERROR: account ${ID} is already registered for ${CA} (${keyfile}). Not registering again." >&2
      return 1
   fi
   if [[ -f "${keyfile}" ]]
   then
      ## dehydrated only removes the key on its own failure path; an interrupted run can leave it without registration_info.json
      echo "ERROR: a previous registration of ${ID} for ${CA} was incomplete: ${keyfile} exists but ${regfile} does not." >&2
      echo "       Check and remove ${ACMEDIR}/accounts_${ID}/${hash} manually, then run --register-account again." >&2
      return 1
   fi

   ## Prompt for the EAB values on the terminal (HMAC not echoed); one fd so both lines come from the same stream
   if ! exec 8<"${tty}"
   then
      echo "ERROR: cannot read from ${tty}." >&2
      return 1
   fi
   printf "EAB_KID: " >&2
   IFS= read -r -u 8 kid
   printf "EAB_HMAC_KEY (input hidden): " >&2
   IFS= read -r -s -u 8 hmac
   printf "\n" >&2
   exec 8<&-
   kid="${kid%$'\r'}"; hmac="${hmac%$'\r'}"
   if [[ ! "${kid}" =~ ${eab_regex} || ! "${hmac}" =~ ${eab_regex} || ${#kid} -gt 1024 || ${#hmac} -gt 1024 ]]
   then
      kid=""; hmac=""
      echo "ERROR: EAB_KID and EAB_HMAC_KEY must be non-empty and contain only letters, digits and ._~+/=- characters." >&2
      return 1
   fi

   ## Temp config = BASEDIR as for config_<id> + copy of config_<id> + EAB. Created 0600, removed on every exit path.
   trap 'f5_register_cleanup' EXIT
   trap 'f5_register_abort 130' INT
   trap 'f5_register_abort 143' TERM
   trap 'f5_register_abort 129' HUP
   F5_REG_TMP=$(umask 077 && mktemp "${shmdir}/f5acme_register.XXXXXX") || { F5_REG_TMP=""; kid=""; hmac=""; echo "ERROR: cannot create a temp file in ${shmdir}." >&2; return 1; }
   chmod 600 "${F5_REG_TMP}"
   {
      printf "BASEDIR=%q\n" "${ACMEDIR}"
      cat "${ACMEDIR}/config_${ID}"
      printf "\nEAB_KID=%q\nEAB_HMAC_KEY=%q\n" "${kid}" "${hmac}"
   } > "${F5_REG_TMP}"
   kid=""; hmac=""

   ## Register. Output goes to the operator's terminal only, never to the log or the report. dehydrated is called
   ## directly (same as f5_process_dehydrated with an explicit --config) so env can drop SHELLOPTS/BASH_ENV: the
   ## operator's shell must not trace or hook the sourcing of the temp config inside dehydrated.
   env -u SHELLOPTS -u BASH_ENV "${ACMEDIR}/bin/dehydrated" --register --accept-terms --ca "${CA}" --config "${F5_REG_TMP}"
   rc=$?
   f5_register_cleanup
   trap - EXIT INT TERM HUP

   if [[ "${rc}" -ne 0 || ! -f "${keyfile}" ]]
   then
      f5_process_errors "ERROR: --register-account ${ID} (${CA}) failed. See the terminal output. EAB not stored.\n"
      echo "ERROR: registration of ${ID} failed (dehydrated exit code ${rc}). The temporary EAB file has been removed." >&2
      return 1
   fi
   f5_process_errors "INFO --register-account ${ID} (${CA}) registered. Pushing account state to iFile.\n"

   ## Push immediately (as --save would), do not wait for the end of a regular run.
   ## Force the config state push too: CONFSTARTSUM was taken before the config pull and tar xz never removes a
   ## local-only config_<id>, so put would otherwise never send it and the peer could not renew after a failover.
   ## Safe: after the pull, local config* = central config* + local-only files.
   CONFSTATEEXISTS="no"
   f5_process_put_configs

   ## Read the pushed iFiles back: the new account key and config_<id> must really be in the central state
   if ! f5_ifile_contains f5_acme_account_state "accounts_${ID}/${hash}/account_key.pem"
   then
      f5_process_errors "ERROR: --register-account ${ID}: iFile f5_acme_account_state does not contain the new account after the push.\n"
      echo "ERROR: account ${ID} is registered locally, but iFile f5_acme_account_state does not contain it after the push. Run with --save." >&2
      return 1
   fi
   if ! f5_ifile_contains f5_acme_config_state "config_${ID}"
   then
      f5_process_errors "ERROR: --register-account ${ID}: iFile f5_acme_config_state does not contain config_${ID} after the push.\n"
      echo "ERROR: account ${ID} is registered, but iFile f5_acme_config_state does not contain config_${ID} after the push. Run with --local --save." >&2
      return 1
   fi
   echo "Account ${ID} registered for ${CA} and pushed to iFile f5_acme_account_state. Run a config-sync to the device group." >&2
   return 0
}


## Function: process_schedule --> accept a cron string value and create a crontab entry for this utility
f5_process_schedule() {
   local CRON="${1}"

   ## Validate cron string - currently does a basic structure check (to refine later...)
   testcron=$(echo "$CRON" | sed -E 's/^([[:digit:]\,\-\*\/]+)\s([[:digit:]\,\-\*\/]+)\s([[:digit:]\,\-\*\/]+)\s([[:digit:]\,\-\*\/]+)\s([[:digit:]\,\-\*\/]+)$/match/g')
   if [[ "$testcron" == "match" ]]
   then
      # ## Presumably correct cron string entered --> add to crontab

      # ## Get current user
      # myuser=$(whoami)

      # ## Clear out any existing script entry
      # crontab -l |grep -v f5acmehandler | crontab
      ## Reject shell metacharacters in cron string
      local _cron_bad_chars='[;&|$`()>]'
      if [[ "$CRON" =~ $_cron_bad_chars ]]; then
          printf "\nERROR: Cron string contains disallowed characters. No schedule applied.\n\n"
          return 1
      fi

      # ## Write entry to bottom of the file
      # echo "${CRON} ${ACMEDIR}/f5acmehandler.sh" >> /var/spool/cron/${myuser}
      ## Presumably correct cron string entered --> add to crontab via crontab API
      (crontab -l 2>/dev/null | grep -v f5acmehandler; echo "${CRON} ${ACMEDIR}/f5acmehandler.sh") | crontab -

      printf "\nThe f5acmehandler script has been scheduled. Current crontab:\n\n"
      crontab -l | sed 's/^/   /'
      printf "\n\n"

   else
      printf "\nERROR: Please correct the format of supplied cron string. No schedule applied.\n\n"
   fi
}


## Function: process_uninstall --> uninstall the crontab entry
f5_process_uninstall() {
   ## Clear out any existing script entry
   crontab -l |grep -v f5acmehandler | crontab
}


## Function: process_handler_main --> loop through config data group and pass DOMAIN and COMMAND values to client handlers
## Function: dryrun_bucket --> map days until expiry to a distribution bucket
f5_dryrun_bucket() {
   local d="${1}"
   if   (( d < 0 ));  then echo "expired"
   elif (( d <= 3 )); then echo "0-3"
   elif (( d <= 7 )); then echo "4-7"
   elif (( d <= 14 )); then echo "8-14"
   elif (( d <= 30 )); then echo "15-30"
   elif (( d <= 60 )); then echo "31-60"
   elif (( d <= 90 )); then echo "61-90"
   else echo ">90"
   fi
}

## Function: dryrun_threshold --> renewal threshold for a config entry (read in a subshell: no side effects on this run)
f5_dryrun_threshold() {
   local cfg="${ACMEDIR}/config"
   if [[ "${1}" =~ "--config " ]]; then cfg=$(echo "${1}" | sed -E 's/.*--config[[:space:]]+([^[:space:]]+).*/\1/;s/"//g'); fi
   ( THRESHOLD=30; [[ -f "${cfg}" ]] && . "${cfg}" >/dev/null 2>&1; echo "${THRESHOLD}" )
}

## Function: dryrun --> read-only overview of certificate expiry and the work a real run would do.
## Uses only tmsh reads (one data group listing + the bulk certificate cache). No ACME calls, no certificate/iFile changes, no lock.
f5_process_dryrun() {
   local IFS=";" v dom cmd alias ca thr cfg exp date_cert days today today_s b c maxc bar
   local n_total=0 n_invalid=0 n_missing=0 n_expired=0 n_due=0 n_ok=0 n_wild=0
   local min_days="" max_days="" planned started deferred batches pause_total=0
   local -A bucket=() ca_count=() thr_cache=()
   local order=("expired" "0-3" "4-7" "8-14" "15-30" "31-60" "61-90" ">90")
   local records due_file dom_regex='^(\*\.)?([a-zA-Z0-9](([a-zA-Z0-9-]){0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$'

   local dgs dg dgdata
   IFS=' ' read -ra dgs <<< "${DGCONFIG}"
   records=""
   for dg in "${dgs[@]}"
   do
      dgdata=$(tmsh list ltm data-group internal "${dg}" one-line 2>&1)
      if [[ "${dgdata}" =~ "was not found" ]]
      then
         echo "ERROR: cannot read the ${dg} data group" >&2
         return 1
      fi
      records+="$(echo "${dgdata}" | sed -e 's/^.* records { //;s/ \} type string \}//;s/ { data /=/g;s/ \} /;/g;s/ \}//');"
   done
   f5_build_cert_cache

   due_file=$(umask 077 && mktemp)
   today=$(date +%Y%m%d); today_s=$(date -d "${today}" +%s)

   for v in ${records}
   do
      [[ -z "${v}" ]] && continue
      dom=$(echo "${v%%=*}" | sed 's/\\\*/*/g')
      cmd="${v#*=}"
      if [[ -n "${SINGLEDOMAIN}" && "${SINGLEDOMAIN}" != "${dom}" ]]; then continue; fi
      n_total=$(( n_total + 1 ))

      if [[ ! "${dom}" =~ ${dom_regex} || ! "${cmd}" =~ "--ca " ]]; then n_invalid=$(( n_invalid + 1 )); continue; fi
      [[ "${dom}" == \** ]] && n_wild=$(( n_wild + 1 ))

      if [[ "${cmd}" =~ "--alias " ]]
      then alias=$(echo "${cmd}" | sed -E 's/.*(--alias+\s[^[:space:]]+).*/\1/g;s/"//g;s/--alias //g')
      else alias="${dom}"
      fi
      ca=$(echo "${cmd}" | sed -nE 's/.*--ca[[:space:]]+"?([^[:space:]"]+).*/\1/p')
      ca_count[${ca}]=$(( ${ca_count[${ca}]:-0} + 1 ))

      cfg="default"; [[ "${cmd}" =~ "--config " ]] && cfg=$(echo "${cmd}" | sed -E 's/.*--config[[:space:]]+([^[:space:]]+).*/\1/;s/"//g')
      [[ -n "${thr_cache[${cfg}]:-}" ]] || thr_cache[${cfg}]=$(f5_dryrun_threshold "${cmd}")
      thr="${thr_cache[${cfg}]}"
      [[ "${FORCERENEW}" == "yes" ]] && thr=99999

      if ! f5_cert_exists "${alias}"
      then
         n_missing=$(( n_missing + 1 ))
         printf '%s\t%s\n' "-99999" "${dom}" >> "${due_file}"
         continue
      fi

      exp=$(f5_cert_expiration "${alias}")
      date_cert=$(date -d "${exp}" "+%Y%m%d" 2>/dev/null)
      if [[ -z "${date_cert}" ]]; then n_invalid=$(( n_invalid + 1 )); continue; fi
      days=$(( ( $(date -d "${date_cert}" +%s) - today_s ) / 86400 ))
      [[ -z "${min_days}" || ${days} -lt ${min_days} ]] && min_days=${days}
      [[ -z "${max_days}" || ${days} -gt ${max_days} ]] && max_days=${days}
      b=$(f5_dryrun_bucket "${days}")
      bucket[${b}]=$(( ${bucket[${b}]:-0} + 1 ))
      (( days < 0 )) && n_expired=$(( n_expired + 1 ))
      if (( days <= thr ))
      then
         n_due=$(( n_due + 1 ))
         printf '%s\t%s\n' "${days}" "${dom}" >> "${due_file}"
      else
         n_ok=$(( n_ok + 1 ))
      fi
   done

   planned=$(( n_missing + n_due )); started=${planned}; deferred=0
   if (( MAX_RENEWALS_PER_RUN > 0 && planned > MAX_RENEWALS_PER_RUN )); then started=${MAX_RENEWALS_PER_RUN}; deferred=$(( planned - MAX_RENEWALS_PER_RUN )); fi
   batches=0
   if (( BATCH_SIZE > 0 && started > 0 )); then batches=$(( (started + BATCH_SIZE - 1) / BATCH_SIZE )); pause_total=$(( (batches - 1) * BATCH_PAUSE )); fi

   maxc=1; for b in "${order[@]}"; do c=${bucket[${b}]:-0}; (( c > maxc )) && maxc=${c}; done

   echo
   echo "ACME dry run - read-only: no ACME calls, no certificate changes, no F5 writes"
   echo "  Date: $(date '+%Y-%m-%d %H:%M:%S')   Threshold (default config): ${THRESHOLD} days$([[ "${FORCERENEW}" == "yes" ]] && echo '   (--force: everything counts as due)')"
   echo
   echo "Configuration${SINGLEDOMAIN:+ (filtered on ${SINGLEDOMAIN})}"
   printf '  %-34s %s\n' "domains configured"            "${n_total}"
   printf '  %-34s %s\n' "wildcard domains"              "${n_wild}"
   printf '  %-34s %s\n' "invalid entries"               "${n_invalid}"
   printf '  %-34s %s\n' "certificate missing on F5"     "${n_missing}"
   printf '  %-34s %s\n' "expired"                       "${n_expired}"
   printf '  %-34s %s\n' "due for renewal (<= threshold)" "${n_due}"
   printf '  %-34s %s\n' "within threshold (no action)"  "${n_ok}"
   [[ -n "${min_days}" ]] && printf '  %-34s %s\n' "days until expiry (min / max)" "${min_days} / ${max_days}"
   echo
   echo "Time until expiry (days)"
   for b in "${order[@]}"
   do
      c=${bucket[${b}]:-0}
      bar=$(printf '%*s' $(( (c * 30 + maxc - 1) / maxc )) '' | tr ' ' '#')
      printf '  %-8s %5d  %s\n' "${b}" "${c}" "${bar}"
   done
   echo
   echo "Planned work of a real run"
   printf '  %-34s %s\n' "renewals/issues that would start" "${started}"
   printf '  %-34s %s\n' "deferred to next run"          "${deferred}  (MAX_RENEWALS_PER_RUN=${MAX_RENEWALS_PER_RUN})"
   printf '  %-34s %s\n' "batches"                       "${batches} x max ${BATCH_SIZE}, minimum pause time ${pause_total}s (BATCH_PAUSE=${BATCH_PAUSE}s, excl. ACME time)"
   echo
   echo "Domains per CA"
   for c in "${!ca_count[@]}"; do printf '  %-34s %s\n' "${c:-unknown}" "${ca_count[${c}]}"; done
   if [[ -s "${due_file}" ]]
   then
      echo
      echo "Most urgent domains (max 10, soonest first; note: a real run processes in data group order, not by urgency)"
      sort -n "${due_file}" | head -10 | awk -F'\t' '{ printf "  %-45s %s\n", $2, ($1 == -99999 ? "no certificate" : $1 " days") }'
   fi
   echo

   f5_process_errors "INFO DRYRUN: total=${n_total} invalid=${n_invalid} missing=${n_missing} expired=${n_expired} due=${n_due} ok=${n_ok} would_start=${started} deferred=${deferred}\n"
   rm -f "${due_file}"
   return 0
}


f5_process_handler_main() {
   ## Stability guards: global settings, start jitter and single-instance lock
   f5_load_run_settings

   ## Dry run: read-only overview, no lock/jitter/ACME/iFile access
   if [[ "${DRYRUN}" == "yes" ]]
   then
      f5_process_dryrun; local rc=$?
      rm -f "${REPORT}"
      exit ${rc}
   fi

   f5_run_guard

   ## Test for and only run on active BIG-IP
   ACTIVE=$(tmsh show cm failover-status | grep ACTIVE | wc -l)
   if [[ "${ACTIVE}" = "1" ]]
   then
      echo "\n  Processing renewals:" >> ${REPORT}

      ## Call process_get_configs to retrieve centrally stored iFile state data into the local folder
      f5_process_get_configs

      ## Create wellknown folder
      mkdir -p /tmp/wellknown > /dev/null 2>&1

      ## Single bulk listing of all certificates (instead of 2 tmsh calls per domain)
      f5_build_cert_cache
      
      ## Read from the config data group(s), collect the records and loop through key:values
      RUN_START=${SECONDS}
      records=""
      for DG in ${DGCONFIG}; do
         config=true && [[ "$(tmsh list ltm data-group internal ${DG} 2>&1)" =~ "was not found" ]] && config=false
         if ($config); then
            records+="$(tmsh list ltm data-group internal ${DG} one-line | sed -e 's/^.* records { //;s/ \} type string \}//;s/ { data /=/g;s/ \} /;/g;s/ \}//');"
         else
            f5_process_errors "PANIC: There was an error accessing the ${DG} data group. Please re-install.\n"
            echo "    PANIC: There was an error accessing the ${DG} data group" >> ${REPORT}
         fi
      done
      STAT_TOTAL=$(printf '%s' "${records}" | tr ';' '\n' | grep -c .)
      f5_process_errors "INFO Run started: ${STAT_TOTAL} domains configured, BATCH_SIZE=${BATCH_SIZE} BATCH_PAUSE=${BATCH_PAUSE} MAX_RENEWALS_PER_RUN=${MAX_RENEWALS_PER_RUN}\n"
      IFS=";"
      for v in ${records}; do f5_process_handler_config $v; done
      f5_log_summary

      ## Call process_put_configs to push local state data into central iFile store
      f5_process_put_configs

      f5_process_report "${REPORT}"
      # echo -e "$(cat ${REPORT})"
   else
      f5_process_errors "DEBUG START/END The BIG-IP node is not in an ACTIVE state. No renewals processed.\n"
      echo -e "\nThe BIG-IP node is not in an ACTIVE state. No renewals processed.\n" >> ${LOGFILE}
      exit 1
   fi
   return 0
}


## Function: command_help --> display help information in stdout
## Usage: --help
f5_command_help() {
  printf "\nUsage: %s [--help]\n"
  printf "Usage: %s [--force] [--domain <domain>]\n"
  printf "Usage: %s [--dryrun] [--domain <domain>]\n"
  printf "Usage: %s [--listaccounts]\n"
  printf "Usage: %s [--local] --register-account <id> --ca <url>\n"
  printf "Usage: %s [--schedule <cron>]\n"
  printf "Usage: %s [--testrevocation <domain>]\n"
  printf "Usage: %s [--uninstall]\n"
  printf "Usage: %s [--local]\n"
  printf "Usage: %s [--save]\n"
  printf "Usage: %s [--verbose]\n\n"
  printf "Default (no arguments): renewal operations\n"
  printf -- "\nParameters:\n"
  printf " --help:\t\t\tPrint this help information\n"
  printf " --force:\t\t\tForce renewal (override data checks)\n"
  printf " --dryrun:\t\t\tRead-only summary: expiry distribution, due/expired/missing certs and planned work. No renewals\n"
  printf " --domain <domain>:\t\tRenew a single domain (ex. --domain www.f5labs.com)\n"
  printf " --listaccounts:\t\tPrint a list of all registered ACME providers\n"
  printf " --register-account <id> --ca <url>:\n\t\t\t\tOne-time EAB registration of account <id> (needs %s/config_<id>). Prompts for\n\t\t\t\tEAB_KID/EAB_HMAC_KEY on the terminal and pushes the account state to iFile. ACTIVE unit only\n" "${ACMEDIR}"
  printf " --schedule <cron>:\t\tInstall/update the scheduler. See REPO for scheduling instructions\n"
  printf " --testrevocation <domain>:\tAttempt to performs an OCSP revocation check on an existing certificate (domain)\n"
  printf " --uninstall:\t\t\tUninstall the scheduler\n"
  printf " --local:\t\t\tForce use of local config in an HA environment\n"
  printf " --save:\t\t\tForce aave of local config to iFiles in non-HA environment\n"
  printf " --verbose:\t\t\tDump verbose output to stdout\n\n\n"
}


## Function: main --> process command line arguments
f5_main() {
   ## Test for interactive shell
   if [ "`tty`" != "not a tty" ]; then export INTERACTIVE=true; fi

   ## Process commandline
   while (( ${#} )); do
      case "${1}" in
         --help)
           f5_command_help >&2
           exit 0
           ;;

         --listaccounts)
           f5_process_listaccounts
           exit 0
           ;;

         --register-account)
           shift 1
           if [[ -z "${1:-}" || "${2:-}" != "--ca" || -z "${3:-}" ]]; then
             printf "\n--register-account requires <id> --ca <url>. Please see --help:" >&2
             echo >&2
             f5_command_help >&2
             rm -f "${REPORT}"
             exit 1
           fi
           f5_process_register_account "${1}" "${3}"
           rc=$?
           rm -f "${REPORT}"
           exit "${rc}"
           ;;

         --schedule)
           shift 1
           if [[ -z "${1:-}" ]]; then
             printf "\nThe specified command requires an additional parameter. Please see --help:" >&2
             echo >&2
             f5_command_help >&2
             exit 1
           fi
           f5_process_schedule "${1}"
           exit 0
           ;;

         --uninstall)
           f5_process_uninstall
           exit 0
           ;;

         --testrevocation)
           shift 1
           if [[ -z "${1:-}" ]]; then
             printf "\nThe specified command requires an additional parameter. Please see --help:" >&2
             echo >&2
             f5_command_help >&2
             exit 1
           fi
           f5_process_revocation_check "${1}"
           exit 0
           ;;

         --force)
           echo "  Command Line Option Specified: --force" >> ${REPORT}
           FORCERENEW="yes"
           ;;

         --dryrun)
           echo "  Command Line Option Specified: --dryrun" >> ${REPORT}
           DRYRUN="yes"
           ;;

         --save)
           echo "  Command Line Option Specified: --save" >> ${REPORT} 
           SAVECONFIG="yes"
           ;;

         --local)
           echo "  Command Line Option Specified: --local" >> ${REPORT} 
           LOCALCONFIG="yes"
           ;;

         --verbose)
           echo "  Command Line Option Specified: --verbose" >> ${REPORT}
           export VERBOSE="yes"
           ;;

         --domain)
           shift 1
           if [[ -z "${1:-}" ]]; then
             printf "\nThe specified command requires additional an parameter. Please see --help:" >&2
             echo >&2
             f5_command_help >&2
             exit 1
           fi
           echo "  Command Line Option Specified: --domain ${1}" >> ${REPORT}
           SINGLEDOMAIN="${1}"
           ;;

         *)
           f5_process_errors "DEBUG (handler function: main)\n   Launching default renew operations\n"
           ;;
      esac
   shift 1
   done

   ## Call main function
   f5_process_handler_main
}

## Script entry
# REPORT=$(mktemp)
## Test hook: allow sourcing the functions without running the handler
[[ -n "${F5_ACME_SOURCE_ONLY:-}" ]] && return 0
REPORT=$(umask 077 && mktemp)
echo "ACMEv2 Renewal Report: $(date)\n\n" > ${REPORT}
f5_main "${@:-}"




