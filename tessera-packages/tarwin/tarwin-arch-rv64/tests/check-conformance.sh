#!/bin/sh
# rv64 architecture conformance driver.
#
# Discovers every bare-metal probe beside this script and runs it together
# with the freestanding compile, assembly-link, kernel-profile and stack-depth
# gates. Probe scripts keep their existing environmental contract: output
# containing NOT RUN means the machine cannot provide that execution evidence.
# CI and release validation pass --require-run so such output is never a pass.
#
# Usage:
#   check-conformance.sh [--jobs N] [--require-run] [--verbose] [--list]
#                        [substring ...]
#
# With no substring every discovered gate runs. Substrings select matching
# gates (for example `probe`, `check`, `User` or `TimerCounterProbe`).
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

jobs=1
require_run=0
verbose=0
list_only=0
while [ $# -gt 0 ]; do
  case "$1" in
    --jobs)
      [ $# -ge 2 ] || { echo "usage: check-conformance.sh [--jobs N] [--require-run] [--verbose] [--list] [substring ...]" >&2; exit 2; }
      jobs=$2
      shift 2
      ;;
    --jobs=*)
      jobs=${1#--jobs=}
      shift
      ;;
    --require-run)
      require_run=1
      shift
      ;;
    --verbose)
      verbose=1
      shift
      ;;
    --list)
      list_only=1
      shift
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "unknown option: $1" >&2
      echo "usage: check-conformance.sh [--jobs N] [--require-run] [--verbose] [--list] [substring ...]" >&2
      exit 2
      ;;
    *)
      break
      ;;
  esac
done
case "$jobs" in
  ''|*[!0-9]*|0)
    echo "--jobs must be a positive decimal integer" >&2
    exit 2
    ;;
esac

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT HUP INT TERM
mkdir "$out/logs" "$out/results"

# check-image-general-registers.sh is intentionally absent: it is the utility
# invoked by image-producing gates with a linked ELF argument, not a gate that
# can run with no input. The order here is compile/link evidence before
# machine-code profile evidence and finally the linked-image depth evidence.
{
  for file in check-compile-queue.sh check-embedded.sh check-entry-assembly.sh check-kernel-profile.sh check-stack-depth.sh; do
    if [ -f "$here/$file" ]; then
      name=${file#check-}
      name=${name%.sh}
      printf 'check|%s|%s\n' "$name" "$here/$file"
    fi
  done
  find "$here" -mindepth 2 -maxdepth 2 -type f -path '*/run.sh' 2>/dev/null | sort | while IFS= read -r script; do
    directory=${script%/*}
    printf 'probe|%s|%s\n' "${directory##*/}" "$script"
  done
} >"$out/all"

if [ "$#" -eq 0 ]; then
  cp "$out/all" "$out/selected"
else
  : >"$out/matches"
  for substring in "$@"; do
    awk -F '|' -v needle="$substring" 'index($1 "|" $2, needle) { print }' \
      "$out/all" >>"$out/matches"
  done
  sort -u "$out/matches" >"$out/selected"
fi

total=$(wc -l <"$out/selected" | tr -d ' ')
if [ "$total" -eq 0 ]; then
  echo "no rv64 conformance gate matched" >&2
  exit 2
fi

if [ "$list_only" -eq 1 ]; then
  while IFS='|' read -r kind name path; do
    printf '%s\t%s\n' "$kind" "$name"
  done <"$out/selected"
  exit 0
fi

run_one() { # index, kind, name, path
  index=$1
  kind=$2
  name=$3
  path=$4
  log="$out/logs/$index-$name.log"
  start=$(date +%s)
  set +e
  sh "$path" >"$log" 2>&1
  status=$?
  set -e
  end=$(date +%s)
  if [ "$status" -eq 0 ] && grep -Fq 'NOT RUN' "$log"; then
    outcome=skipped
  elif [ "$status" -eq 0 ]; then
    outcome=passed
  else
    outcome=failed
  fi
  printf '%s|%s|%s|%s|%s\n' "$outcome" "$kind" "$name" "$((end - start))" "$log" \
    >"$out/results/$index"
  return 0
}

# Gate processes are independent QEMU instances or independent compilations.
# Launching in bounded batches keeps ordering deterministic in the report while
# still letting a multi-core validation machine overlap long bare-metal runs.
index=0
active=0
while IFS='|' read -r kind name path; do
  index=$((index + 1))
  printf 'starting %d/%s %-7s %s\n' "$index" "$total" "$kind" "$name"
  run_one "$index" "$kind" "$name" "$path" &
  active=$((active + 1))
  if [ "$active" -ge "$jobs" ]; then
    wait
    active=0
  fi
done <"$out/selected"
wait

passed=0
skipped=0
failed=0
index=0
while [ "$index" -lt "$total" ]; do
  index=$((index + 1))
  result="$out/results/$index"
  if [ ! -f "$result" ]; then
    echo "internal conformance-driver error: gate $index left no result" >&2
    failed=$((failed + 1))
    continue
  fi
  IFS='|' read -r outcome kind name seconds log <"$result"
  case "$outcome" in
    passed) passed=$((passed + 1)) ;;
    skipped) skipped=$((skipped + 1)) ;;
    *) failed=$((failed + 1)) ;;
  esac
  printf '%-7s %-36s %ss\n' "$outcome" "$name" "$seconds"
  show_log=0
  if [ "$verbose" -eq 1 ] || [ "$outcome" = failed ]; then
    show_log=1
  elif [ "$outcome" = skipped ] && [ "$require_run" -eq 1 ]; then
    show_log=1
  fi
  if [ "$show_log" -eq 1 ]; then
    sed 's/^/  | /' "$log"
  elif [ "$outcome" = skipped ]; then
    grep -m1 -F 'NOT RUN' "$log" | sed 's/^/  | /' || true
  fi
done

echo "rv64 conformance: $passed passed, $skipped skipped, $failed failed ($total gates)"
if [ "$failed" -ne 0 ]; then
  exit 1
fi
if [ "$require_run" -eq 1 ] && [ "$skipped" -ne 0 ]; then
  echo "rv64 conformance: skipped execution evidence is a failure with --require-run" >&2
  exit 1
fi
