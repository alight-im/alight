#!/bin/sh
# Build and execute the hosted kernel conformance driver end to end. Each
# selected case boots a fresh production TarwinArchHostedMachine and writes
# the driver-owned machine-readable evidence envelope. This is hosted macOS
# development evidence only: the hosted envelope is deliberately not native
# aarch64/x64/rv64 acceptance evidence. With a work-directory argument the
# evidence remains there for the host-suite runner to publish; without one
# the evidence scratch is removed after the check while SwiftPM's normal
# package build directory is reused.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$here/.." && pwd)
. "$here/swiftq.sh"

if [ "$(uname -s)" != Darwin ]; then
  echo "hosted kernel conformance requires macOS; not run on $(uname -s)" >&2
  exit 2
fi
command -v nice >/dev/null 2>&1 || {
  echo "nice is required for shared build machines" >&2
  exit 2
}
if [ "$#" -gt 1 ]; then
  echo "usage: sh check-hosted-kernel-conformance.sh [empty-work-directory]" >&2
  exit 2
fi
created_work=no
if [ "$#" -eq 1 ]; then
  work=$1
  if [ ! -d "$work" ]; then
    echo "work directory does not exist: $work" >&2
    exit 2
  fi
else
  work=$(mktemp -d)
  created_work=yes
fi
cleanup() {
  if [ "$created_work" = yes ]; then rm -rf "$work"; fi
}
trap cleanup EXIT
trap 'exit 1' INT TERM

package="$root/tarwin-arch-hosted/conformance"
if [ ! -f "$package/Package.swift" ]; then
  echo "hosted conformance package is missing" >&2
  exit 2
fi

# Object enforcement, the IPC channel/port/ring/call population, syscall
# dispatch origin and user-copy validation, the implemented scheduling and
# time population, the complete memory, allocator, loader and security
# behavior populations, the whole boot-and-update behavior set and the exact
# CPU limit are the core user-mode population. The driver itself can run the
# complete hosted registry; this gate keeps the recurring integration
# evidence bounded while still booting one fresh kernel composition per case
# across the behavior a hosted user-mode kernel must answer for before
# device, power, probe, trace and deep-limit evidence.
cases='objects.handle-lifetime
objects.types-rights-signals
ipc.ring
ipc.channel
ipc.port
ipc.call
ipc.cancel
ipc.peer-death
hosted.syscall.dispatch-origin-arguments
hosted.syscall.user-copy-fault-isolation
sched.precedence-starvation
sched.fairness
sched.inheritance-donation
sched.work-interval
sched.heterogeneous-placement
sched.kernel-floating-point
sched.lazy-extended-vector
sched.preemption-critical-section
sched.deadline-admission-budget
time.clock-page
time.timer-deadlines
memory.cow
memory.file
memory.compression-swap
memory.purge-jetsam
memory.large-pages
memory.tags
memory.sva
allocator.type-isolation
allocator.zero-tag-quarantine
allocator.failure
loader.relocations
loader.image-integrity
loader.page-integrity
loader.expiry-revocation
loader.train-target
loader.trust-state
security.control-flow
security.shadow-stack
security.return-control-flow
security.indirect-control-flow
security.code-pointer-integrity
security.speculation-cpu-model
security.capability-only
security.measured-firmware
security.cpu-admission
security.user-memory
security.gated-writer
security.key-isolation
security.attestation-challenge
boot.ab-fallback
boot.rollback
boot.recovery
boot.soft-reboot
boot.live-update
limits.cpus'
case_count=$(printf '%s\n' "$cases" | awk 'NF { count += 1 } END { print count + 0 }')

# SwiftPM's normal package build directory is deliberate here, exactly as for
# the host-suite Swift entries: this large dependency graph must not be
# recompiled into a fresh scratch copy on every validation run.
tarwin_conformance_swiftq swift build -j 2 --package-path "$package" --product tarwin-hosted-conformance
bin_dir=$(tarwin_conformance_swiftq swift build --package-path "$package" --show-bin-path)
runner="$bin_dir/tarwin-hosted-conformance"
if [ ! -x "$runner" ]; then
  echo "hosted conformance driver was not produced" >&2
  exit 1
fi

list="$work/hosted-case-list.tsv"
nice -n 10 "$runner" --list >"$list"
for key in $cases; do
  matches=$(awk -F '\t' -v key="$key" '$1 == "case" && $2 == key { count += 1 } END { print count + 0 }' "$list")
  if [ "$matches" != 1 ]; then
    echo "hosted conformance registry does not contain exactly one $key case" >&2
    exit 1
  fi
done

evidence="$work/evidence"
if [ -e "$evidence" ]; then
  echo "evidence directory already exists: $evidence" >&2
  exit 2
fi
set --
for key in $cases; do
  set -- "$@" --case "$key"
done
if ! nice -n 10 "$runner" --output "$evidence" --build conformance-hosted-check --timeout 180 "$@" >"$work/driver.out" 2>"$work/driver.err"; then
  cat "$work/driver.out" >&2
  cat "$work/driver.err" >&2
  echo "hosted kernel conformance execution failed" >&2
  exit 1
fi

# The driver reports every selected case exactly once as a pass. Its zero
# exit already implies that, but the integration evidence includes the report
# itself rather than trusting process status alone.
for key in $cases; do
  rows=$(awk -F '\t' -v key="$key" '$1 == key { count += 1; if ($2 != "pass") bad = 1 } END { print (count == 1 && !bad) ? 1 : 0 }' "$work/driver.out")
  if [ "$rows" != 1 ]; then
    echo "driver output does not record exactly one passing row for $key" >&2
    exit 1
  fi
done

tab=$(printf '\t')
ends_in_lf() {
  [ "$(tail -c 1 "$1" | od -An -tx1 | tr -d ' \n')" = 0a ]
}
index="$evidence/hosted-conformance.tsv"
if [ ! -f "$index" ] || [ -L "$index" ]; then
  echo "hosted conformance index is missing or not a regular file" >&2
  exit 1
fi
if [ "$(sed -n '1p' "$index")" != "tarwin-hosted-conformance${tab}v1${tab}26.11.1" ]; then
  echo "hosted conformance index has the wrong envelope header" >&2
  exit 1
fi
if [ "$(tail -n 1 "$index")" != "end${tab}tarwin-hosted-conformance" ] || ! ends_in_lf "$index"; then
  echo "hosted conformance index is unterminated" >&2
  exit 1
fi
indexed=$(awk -F '\t' '$1 == "case" { count += 1 } END { print count + 0 }' "$index")
if [ "$indexed" != "$case_count" ]; then
  echo "hosted conformance index has $indexed case rows, expected $case_count" >&2
  exit 1
fi
if ! awk -F '\t' -v build="conformance-hosted-check" '
  function uuid(value, i, character) {
    if (length(value) != 36) return 0
    for (i = 1; i <= 36; i += 1) {
      character = substr(value, i, 1)
      if (i == 9 || i == 14 || i == 19 || i == 24) {
        if (character != "-") return 0
      } else if (character !~ /^[0-9A-Fa-f]$/) {
        return 0
      }
    }
    return 1
  }
  $1 == "collection" { collections += 1; if (!uuid($2) || NF != 2) bad = 1 }
  $1 == "arch" { archs += 1; if (($2 != "aarch64" && $2 != "x64") || NF != 2) bad = 1 }
  $1 == "build" { builds += 1; if ($2 != build || NF != 2) bad = 1 }
  $1 == "end" { ends += 1; if ($2 != "tarwin-hosted-conformance" || NF != 2) bad = 1 }
  END {
    if (!bad && collections == 1 && archs == 1 && builds == 1 && ends == 1) exit 0
    exit 1
  }' "$index"; then
  echo "hosted conformance index has malformed or duplicated binding rows" >&2
  exit 1
fi
collection=$(awk -F '\t' '$1 == "collection" { print $2; exit }' "$index")
arch=$(awk -F '\t' '$1 == "arch" { print $2; exit }' "$index")
build=$(awk -F '\t' '$1 == "build" { print $2; exit }' "$index")
if [ -z "$collection" ] || { [ "$arch" != aarch64 ] && [ "$arch" != x64 ]; } || [ "$build" != conformance-hosted-check ]; then
  echo "hosted conformance index has an invalid collection, architecture or build binding" >&2
  exit 1
fi

for key in $cases; do
  capture="$evidence/$key.log"
  if [ ! -f "$capture" ] || [ -L "$capture" ]; then
    echo "capture for $key is missing or not a regular file" >&2
    exit 1
  fi
  if ! ends_in_lf "$capture"; then
    echo "capture for $key is not newline terminated" >&2
    exit 1
  fi
  index_rows=$(awk -F '\t' -v key="$key" -v file="$key.log" '
    $1 == "case" && $2 == key && $4 == "pass" && $6 == file { count += 1 }
    END { print count + 0 }' "$index")
  if [ "$index_rows" != 1 ]; then
    echo "index does not bind exactly one passing capture for $key" >&2
    exit 1
  fi
  if ! awk -F '\t' -v key="$key" -v collection="$collection" -v arch="$arch" -v build="$build" '
    NR == 1 && ($1 != "tarwin-hosted-case" || $2 != "v1" || $3 != "26.11.1" || NF != 3) { bad = 1 }
    $1 == "collection" { collections += 1; if ($2 != collection || NF != 2) bad = 1 }
    $1 == "key" { keys += 1; if ($2 != key || NF != 2) bad = 1 }
    $1 == "arch" { archs += 1; if ($2 != arch || NF != 2) bad = 1 }
    $1 == "build" { builds += 1; if ($2 != build || NF != 2) bad = 1 }
    $1 == "status" { statuses += 1; if ($2 != "pass" || NF != 2) bad = 1 }
    $1 == "end" { ends += 1; if ($2 != "tarwin-hosted-case" || NF != 2) bad = 1 }
    $1 != "tarwin-hosted-case" && $1 != "collection" && $1 != "key" && $1 != "suite" && $1 != "arch" && $1 != "build" && $1 != "status" && $1 != "end" && $1 != "summary" { evidence_rows += 1 }
    END {
      if (!bad && collections == 1 && keys == 1 && archs == 1 && builds == 1 && statuses == 1 && ends == 1 && evidence_rows > 0) exit 0
      exit 1
    }' "$capture"; then
    echo "capture for $key is malformed, unbound, non-passing or empty" >&2
    exit 1
  fi
done

cat "$work/driver.out"
echo "hosted kernel conformance: $case_count fresh-machine cases passed with validated hosted evidence"
