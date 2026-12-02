#!/usr/bin/env bash
# TSV: user<TAB>source<TAB>destination (empty destination = local only)
set -Eeuo pipefail
umask 077
usage(){ echo "Usage: $0 PLAN.tsv [--execute]"; }
[[ $# == 1 || $# == 2 ]] || { usage; exit 2; }
execute=0; if (( $# == 2 )); then [[ $2 == --execute ]] || { usage; exit 2; }; execute=1; fi
plan=$1
worker="$(dirname -- "$(realpath -e -- "$0")")/archive_directory.sh"
[[ -r $plan && -x $worker ]] || { echo 'Missing plan or executable worker' >&2; exit 2; }
# Parse all rows before doing any work; preserve empty TSV fields.
declare -a users=() sources=() destinations=() targets=()
line=0
while IFS= read -r row || [[ -n $row ]]; do
 ((line+=1)); row=${row%$'\r'}
 [[ -z $row || $row == \#* ]] && continue
 [[ $row == $'user\tsource\tdestination' ]] && continue
 [[ $row == *$'\t'* ]] || { echo "Invalid TSV line $line" >&2; exit 2; }
 user=${row%%$'\t'*}; rest=${row#*$'\t'}
 [[ $rest == *$'\t'* ]] || { echo "Missing third field on line $line" >&2; exit 2; }
 src=${rest%%$'\t'*}; dst=${rest#*$'\t'}
 [[ -n $user && $src == /* && $dst != *$'\t'* && -d $src && ! -L $src ]] || { echo "Invalid user/source/destination on line $line" >&2; exit 2; }
 src=$(realpath -e -- "$src"); [[ $src != / ]] || exit 2
 [[ $src != *$'\t'* && $src != *$'\n'* && $src != *$'\r'* ]] || exit 2
 [[ $(stat -c %U -- "$src") == "$user" ]] || { echo "Owner mismatch on line $line: $src" >&2; exit 2; }
 target="${src}_archive"
 if [[ -n $dst ]]; then
  if [[ $dst == *:* ]]; then
   [[ ${dst%%:*} =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.@-]*$ && ${dst#*:} == /* ]] || exit 2
  else
   [[ $dst == /* && -d $dst ]] || exit 2
   dst=$(realpath -e -- "$dst")
  fi
  target="${dst%/}/$(basename -- "$src")_archive"
 fi
 [[ ! -e ${src}_archive && ! -L ${src}_archive && ! -e ${src}_ARCHIVED.txt && ! -L ${src}_ARCHIVED.txt ]] || { echo "Existing archive/placeholder: $src" >&2; exit 2; }
 if [[ $target != *:* ]]; then [[ ! -e $target && ! -L $target ]] || { echo "Existing target: $target" >&2; exit 2; }; fi
 users+=("$user"); sources+=("$src"); destinations+=("$dst"); targets+=("$target")
done < "$plan"
(( ${#sources[@]} > 0 )) || { echo 'Empty plan' >&2; exit 2; }
for i in "${!sources[@]}"; do
 for j in "${!sources[@]}"; do
  a=${sources[i]}; b=${sources[j]}; t=${targets[i]}
  if (( i != j )); then
   [[ $a != "$b" && $a != "$b/"* && $b != "$a/"* && $t != "${targets[j]}" ]] || { echo "Overlapping sources or duplicate targets: $a / $b" >&2; exit 2; }
  fi
  [[ $t != "$b" && $t != "$b/"* && $b != "$t/"* ]] || { echo "Target overlaps source: $t / $b" >&2; exit 2; }
 done
done
printf 'Validated %s jobs (remote destination existence checked by worker at execution).\n' "${#sources[@]}"
for i in "${!sources[@]}"; do printf '%s: %q -> %q\n' "${users[i]}" "${sources[i]}" "${targets[i]}"; done
(( execute )) || { echo 'Dry run only. Stop all writes before running with --execute.'; exit 0; }
report=$(mktemp -- "./archive_batch_$(date +%Y%m%d_%H%M%S)_XXXXXX.tsv")
log=${report%.tsv}.log
printf 'user\tsource\tdestination\tstatus\texit_code\tfinished_at\n' > "$report"
fail=0
for i in "${!sources[@]}"; do
 args=("${sources[i]}"); [[ -z ${destinations[i]} ]] || args+=(--move "${destinations[i]}")
 printf '\n%s Starting %q\n' "$(date -Is)" "${sources[i]}" | tee -a "$log"
 # Disable errexit only for the pipeline; capture both statuses immediately.
 set +e
 "$worker" "${args[@]}" 2>&1 | tee -a "$log"
 codes=("${PIPESTATUS[@]}")
 set -e
 rc=${codes[0]}; if (( codes[1] != 0 )); then echo 'Batch log write failed; stopping' >&2; exit 1; fi
 status=SUCCESS; if (( rc != 0 )); then status=FAILED_INSPECT; fail=1; fi
 printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${users[i]}" "${sources[i]}" "${targets[i]}" "$status" "$rc" "$(date -Is)" >> "$report"
done
printf 'Report: %s\nLog: %s\n' "$report" "$log"
exit "$fail"
