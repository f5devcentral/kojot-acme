#!/usr/bin/env bash
## Runs every tests/*.sh (except lib.sh and run.sh); exits non-zero on any failure
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RC=0
for t in "${DIR}"/*.sh; do
   case "$(basename "$t")" in lib.sh|run.sh) continue ;; esac
   echo "== $(basename "$t")"
   bash "$t" || RC=1
done
exit ${RC}
