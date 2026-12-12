#!/bin/sh
# Machine-code gates, freestanding probes, boot integration and hosted user-mode checks.
#
# The harness deliberately does not run under `set -e`: it is the root
# integration gate, and the verdict of every gate is independent evidence.
# Failing fast on the first broken gate would mean the boot matrix, the
# hosted user-mode suites and the macOS integration paths behind it never
# execute at all on exactly the runs where their evidence matters most.
# Instead every gate invocation records its verdict — the file-of-record
# accounting the summary at the end of the run reports — and a failing
# gate never prevents the remaining ones. `set -u` stays: an unset harness
# variable is harness breakage, not evidence.
#
# TARWIN_GATE_SELECT scopes the run to a subset of gates: a comma-separated
# list of case-insensitive substrings matched against each gate's recorded
# name — the script path for script gates, `swift suite <package path>`
# for host suites. A boot-chain-only validation
# (TARWIN_GATE_SELECT=boot-tests), one package's evidence or one
# architecture's probes then cost minutes rather than the whole matrix,
# which is how a scoped change is validated without losing the independence
# of the full run every gate executes in. The selection never changes a
# verdict: a deselected gate is recorded in gate-deselected rather than
# executed, and the closing summary counts the deselection beside the
# executed and skipped gates so a scoped green run never reads as a full
# one. A selection reaching no gate at all — a mistyped substring or a
# gate since renamed — is not a green run either: the run executed nothing
# and carries no evidence, so the summary reports the selection itself and
# exits nonzero rather than letting automation lose its coverage silently.
# Unset or empty, every gate runs.
#
# TARWIN_VERDICT_REPORT names a file the run writes its machine-readable
# verdict accounting into: the CI half of the root integration gate, where
# automation consuming the run no longer parses the interleaved human
# diagnostics. The format is tab-separated text — never JSON, which the
# repository rules forbid for a new format of ours — one record per line:
#
#   # tarwin platform-tests verdict report	v1
#   run	<passed|failed|harness-error>
#   counts	executed=<n>	skipped=<n>	deselected=<n>	failed=<n>
#   record	executed	<gate name>
#   record	failed		<gate name>
#   record	skipped		<gate name>
#   record	deselected	<gate name>
#
# The records are exactly the run's verdict accounting, one row per record
# rather than one row per gate: a composite gate can carry more than one
# kind of evidence in one run — boot-tests.sh executes its composition rows
# while its deeper rows skip for missing machine-local firmware — so a
# per-gate unification would either hide the skip or hide the execution.
# Consumers apply their own precedence; the harness reports what it
# recorded. The gate name is the last field and may contain spaces, never
# tabs. A run whose verdict accounting itself could not be written carries
# no reliable evidence: the report then holds only `run	harness-error`,
# and the run exits nonzero either way. The report write is part of the
# run's evidence: when the operator names a report the run cannot write,
# the run fails closed rather than letting automation read a missing or
# truncated report as a green one. Its destination is probed before the
# first gate executes, so a CI invocation with an unwritable artifact path
# fails as harness configuration rather than spending the whole matrix to
# discover the same fact at the end. Publication is atomic on the report's
# own filesystem: the complete document is written to a temporary sibling
# and then renamed over the destination, so a consumer never reads a
# truncated prefix of an otherwise passing or failing run. If the harness
# itself exits before final verdict publication, its exit trap attempts to
# publish the minimal harness-error document by the same atomic rule; when
# that write succeeds the abnormal termination is machine-distinguishable
# from automation that never ran at all. Unset, no report is written and
# the run's behavior is unchanged.
set -u
root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# verdict_report_finalized records that a complete verdict document — the
# ordinary passed/failed one or the minimal harness-error one — has been
# atomically renamed into place. verdict_report_abandoned suppresses the
# exit trap's second diagnostic where preflight has already proved the
# named destination impossible; in that case no document can be written
# there by definition. Both variables are harness state rather than gate
# evidence, so they live outside the verdict accounting directory whose
# disappearance is itself one of the failures the trap reports.
verdict_report_finalized=
verdict_report_abandoned=

# publish_harness_error_verdict_report writes the two-line document that is
# still evidence when the run never reaches verdict accounting: the schema
# header and `run	harness-error`. It deliberately does not depend on the
# gate accounting directory or the final counts, either of which may be the
# broken half of the harness that caused the exit. The write is a temporary
# sibling plus rename, never a direct prefix write to the consuming path.
publish_harness_error_verdict_report() {
    [ -n "${TARWIN_VERDICT_REPORT:-}" ] || return 0
    harness_report_path=$TARWIN_VERDICT_REPORT
    [ ! -d "$harness_report_path" ] || return 1
    harness_report_directory=$(dirname -- "$harness_report_path") || return 1
    harness_report_name=$(basename -- "$harness_report_path") || return 1
    [ -d "$harness_report_directory" ] || return 1
    harness_report_temporary=$(mktemp "$harness_report_directory/.${harness_report_name}.harness-error.XXXXXX") || return 1
    if {
        printf '# tarwin platform-tests verdict report\tv1\n'
        printf 'run\tharness-error\n'
    } > "$harness_report_temporary" 2>/dev/null &&
        [ -s "$harness_report_temporary" ] &&
        mv -f -- "$harness_report_temporary" "$harness_report_path" 2>/dev/null &&
        [ -f "$harness_report_path" ] && [ -s "$harness_report_path" ]; then
        verdict_report_finalized=yes
        return 0
    fi
    rm -f "$harness_report_temporary"
    return 1
}

platform_tests_exit_trap() {
    platform_tests_exit_status=$?
    trap - EXIT
    if [ -n "${TARWIN_VERDICT_REPORT:-}" ] &&
        [ -z "$verdict_report_finalized" ] && [ -z "$verdict_report_abandoned" ]; then
        if publish_harness_error_verdict_report; then
            echo "platform-tests.sh: the run exited before final verdict publication; wrote harness-error verdict report" >&2
        else
            echo "platform-tests.sh: the run exited before final verdict publication, and the harness-error verdict report could not be written" >&2
        fi
        # A zero status here cannot be a green run: the operator named a
        # machine-readable verdict artifact and the run never produced its
        # final verdict. Preserve every real failure status, but never let
        # a missing final report pass as success because the abnormal exit
        # happened to unwind through status zero.
        if [ "$platform_tests_exit_status" -eq 0 ]; then
            platform_tests_exit_status=1
        fi
    fi
    if [ -n "${out:-}" ]; then
        rm -rf "$out"
    fi
    exit "$platform_tests_exit_status"
}
trap platform_tests_exit_trap EXIT

out=$(mktemp -d) || {
    echo "platform-tests.sh: cannot create the verdict accounting directory" >&2
    exit 1
}

# Probe the report destination before executing any gate. Creating and
# writing a sibling exercises the directory ownership and permission shape
# the final atomic rename needs without overwriting the previous report
# with a placeholder that automation could mistake for this run. A report
# path naming a directory can never be replaced by a file, so it is invalid
# even when that directory is writable.
if [ -n "${TARWIN_VERDICT_REPORT:-}" ]; then
    report_preflight_path=$TARWIN_VERDICT_REPORT
    report_preflight_directory=$(dirname -- "$report_preflight_path")
    report_preflight_name=$(basename -- "$report_preflight_path")
    report_preflight_temporary=
    if [ -d "$report_preflight_path" ] || [ ! -d "$report_preflight_directory" ]; then
        :
    else
        report_preflight_temporary=$(mktemp "$report_preflight_directory/.${report_preflight_name}.preflight.XXXXXX" 2>/dev/null || true)
        if [ -n "$report_preflight_temporary" ]; then
            if ! printf 'preflight\n' > "$report_preflight_temporary" 2>/dev/null; then
                rm -f "$report_preflight_temporary"
                report_preflight_temporary=
            else
                rm -f "$report_preflight_temporary"
            fi
        fi
    fi
    if [ -z "$report_preflight_temporary" ]; then
        echo "platform-tests.sh: cannot write the verdict report $report_preflight_path" >&2
        echo "platform-tests.sh: the destination is invalid before the first gate executes" >&2
        verdict_report_abandoned=yes
        exit 1
    fi
fi

# Gate verdict accounting is itself part of the harness's evidence. The
# marker below is inverted deliberately: once it has been created, removing
# it needs no free storage, so even a subshell that discovers an accounting
# append can no longer be written can still make the final summary fail
# closed. Without that fail-closed path a full or damaged temporary volume
# would turn missing gate records into a green run carrying no evidence.
if ! : > "$out/gate-accounting-writes-ok"; then
    echo "platform-tests.sh: cannot initialise gate verdict accounting in $out" >&2
    exit 1
fi
record_gate_line() {
    [ -f "$out/gate-accounting-writes-ok" ] || return 1
    if ! printf '%s\n' "$2" >> "$out/$1"; then
        rm -f "$out/gate-accounting-writes-ok"
        return 1
    fi
}
mark_gate_selection_reached() {
    [ -f "$out/gate-accounting-writes-ok" ] || return 1
    if ! : >> "$out/gate-selection-reached"; then
        rm -f "$out/gate-accounting-writes-ok"
        return 1
    fi
}

# Gate verdict accounting. Every executed gate appends its name to
# gate-executed exactly once, and a gate whose verdict is a failure
# appends its name to gate-failures. Both are files rather than shell
# variables because most gates execute inside subshells whose variable
# assignments never propagate back. note_gate_failure is the explicit
# recording path for gates whose exit status carries more than pass/fail
# — boot-tests.sh exits 2 for missing machine-local harness evidence —
# and for direct host tool invocations. tarwin_gate_no_record exempts one
# invocation of run_script from the automatic recording, for the caller
# that reads the real exit status itself and records the distinction.
note_gate_failure() {
    record_gate_line gate-failures "$1"
}

# Machine-local absence is evidence of a different kind: a gate the host
# cannot execute is missing harness evidence, never a failure, but the run
# still records it in gate-skipped. Without that record the closing summary
# reads "none failed" on a host where half the matrix never executed, which
# is indistinguishable from a full green run. The helper emits the same
# skip line the gates always printed, so the interleaved reporting of which
# gate missed which equipment is unchanged; the accounting is what is new.
# Every skip message names its gate before the first colon, and that label
# is what the file records.
skip_gate() {
    echo "$1" >&2
    record_gate_line gate-skipped "${1%%:*}"
}

# TARWIN_GATE_SELECT deselects a gate before it executes: the recorded name
# — the script path or `swift suite <package path>` — matched case-
# insensitively against each comma-separated substring selects the gate
# when any one matches. Commas are the only separator: gate names carry
# spaces (`W1 embedded composition (aarch64-none-none-elf)`), so a space
# inside one selector is part of the substring rather than a split. A
# deselected gate is missing evidence of a third kind: neither executed nor
# failed nor skipped for missing host equipment, but set aside by the
# operator, which gate-deselected records so the closing summary's count
# keeps a scoped run distinguishable from a full one. The test sits at the
# entry of the execution helpers rather than after their equipment probes,
# so a scoped run neither compiles nor probes machine-local harness
# equipment for gates the operator set aside.
# Normalize the operator's list once: scoped runs walk hundreds of gates,
# so reparsing and lowercasing the same selectors in every test would make
# the accounting costlier than the equipment probes the selection exists to
# avoid. Commas are the only separator: gate names carry spaces (`W1
# embedded composition (aarch64-none-none-elf)`), so a space inside one
# selector is part of the substring rather than a split. Marginal whitespace
# is the operator's list formatting, never part of the substring; internal
# spaces of a gate name stay significant.
gate_selection_normalized_state=
gate_selection_normalized=
normalize_gate_selection() {
    [ -n "$gate_selection_normalized_state" ] && return 0
    gate_selection_normalized_state=yes
    gate_selection_normalized=$(printf '%s' "$TARWIN_GATE_SELECT" | awk '
        BEGIN { RS = "," }
        {
            sub(/^[[:space:]]*/, "")
            sub(/[[:space:]]*$/, "")
            if ($0 != "") printf "%s,", tolower($0)
        }
    ')
}

gate_selected() {
    [ -z "${TARWIN_GATE_SELECT:-}" ] && return 0
    normalize_gate_selection
    gate_select_name=$1
    case $gate_select_name in
        *[A-Z]*) gate_select_name=$(printf '%s' "$gate_select_name" | tr 'A-Z' 'a-z') ;;
    esac
    gate_select_verdict=1
    # Word splitting never enters the parse: each comma-separated selector
    # is one substring exactly as written, spaces included. The normalized
    # form ends every selector in a comma, so the last one ends the same way
    # every earlier one does.
    gate_select_rest=$gate_selection_normalized
    while [ -n "$gate_select_rest" ]; do
        gate_select_word=${gate_select_rest%%,*}
        gate_select_rest=${gate_select_rest#*,}
        case $gate_select_name in
            *"$gate_select_word"*) gate_select_verdict=0 ;;
        esac
    done
    if [ "$gate_select_verdict" -eq 0 ]; then
        # A selection that reaches at least one gate is a real selection.
        # Record the reach in a file rather than a variable because most
        # verdicts are decided inside subshells; the closing summary reads
        # this file to distinguish a scoped run from a vacuous one, where a
        # mistyped or renamed selector matched no gate the harness knows
        # and the run carries no evidence at all.
        mark_gate_selection_reached
    fi
    return "$gate_select_verdict"
}

note_gate_deselected() {
    record_gate_line gate-deselected "$1"
}

# Composite boot gates sometimes share one expensive equipment probe (a QEMU
# machine shape, a firmware image layout or an embedded toolchain) across
# several scripts. Decide the selection before that probe: when none of the
# scripts is selected each is recorded as deselected and the probe never
# runs; when at least one is selected the probe runs once and each script's
# execution helper still applies its own verdict below.
select_gate_group() {
    select_group_verdict=1
    for select_group_gate in "$@"; do
        if gate_selected "$select_group_gate"; then
            select_group_verdict=0
        fi
    done
    if [ "$select_group_verdict" -ne 0 ]; then
        for select_group_gate in "$@"; do
            note_gate_deselected "$select_group_gate"
        done
    fi
    return "$select_group_verdict"
}

# Compiler-capability and embedded-toolchain discovery are execution
# preparation, not freestanding evidence. A selection naming only host
# suites must not pay for those probes merely because the harness later
# walks past embedded gates it will deselect on entry. The harness's script
# references are the complete list of script gates it can reach, so one
# conservative scan decides whether any script gate is selected at all; a
# host-suite-only or impossible selection then makes the embedded discovery
# report inability without invoking the compiler. The scan is conservative
# because script gates include assembly-only probes: selecting one still
# permits embedded discovery even when no Embedded Swift gate matches.
script_gate_selection_state=
any_script_gate_selected() {
    [ -z "${TARWIN_GATE_SELECT:-}" ] && return 0
    if [ -z "$script_gate_selection_state" ]; then
        script_gate_selection_state=1
        for script_gate_reference in $(grep -o '\$root/[A-Za-z0-9_./+-]*\.sh' "$0" | sort -u); do
            script_gate_path=$root/${script_gate_reference#\$root/}
            if gate_selected "$script_gate_path"; then
                script_gate_selection_state=0
                break
            fi
        done
    fi
    return "$script_gate_selection_state"
}

# Host-suite equipment probes sometimes stand between the selection and
# run_swift_gate (a deployment-floor exclusion or an emulator inventory, for
# example). This is the same verdict the gate itself applies, lifted for
# those probes so a deselected suite is recorded before them rather than
# misreported as missing equipment.
swift_suite_selected() {
    if gate_selected "swift suite $1"; then
        return 0
    fi
    note_gate_deselected "swift suite $1"
    return 1
}

# Host SwiftPM execution evidence. A zero-test suite, a mistyped filter that
# selects nothing or a suite every case of which the host skips exits green at
# the command layer on several SwiftPM versions while carrying no integration
# evidence at all. The harness therefore requires positive execution evidence
# before it accepts a green exit. XCTest is the serial runner's evidence in
# its own result lines (`Test Case ... passed`; skipped cases do not carry
# that verdict), while Swift Testing writes xUnit beside it. Swift Testing
# writes the sibling `<name>-swift-testing.xml` when a package mixes the two
# test libraries; count both files. The count is a tag scan rather than XML
# deserialization: the harness needs only whether test-case evidence exists,
# and concatenating the two independent documents is sufficient for that
# count. XCTest's own xUnit output exists only in SwiftPM's parallel runner,
# so switching every suite to parallel execution merely for accounting would
# change the behavior under test rather than measure it.
swift_suite_xunit_tag_counts() {
    swift_xunit_file=$1
    swift_testing_xunit_file=${swift_xunit_file%.xml}-swift-testing.xml
    swift_xunit_present=
    for swift_xunit_input in "$swift_xunit_file" "$swift_testing_xunit_file"; do
        if [ -f "$swift_xunit_input" ]; then
            swift_xunit_present=yes
        fi
    done
    if [ -z "$swift_xunit_present" ]; then
        printf '0 0\n'
        return 0
    fi
    {
        if [ -f "$swift_xunit_file" ]; then
            cat "$swift_xunit_file"
        fi
        if [ -f "$swift_testing_xunit_file" ]; then
            cat "$swift_testing_xunit_file"
        fi
    } | awk '
        function count_tag(text, tag, count, position) {
            count = 0
            while ((position = index(text, tag)) != 0) {
                count += 1
                text = substr(text, position + length(tag))
            }
            return count
        }
        {
            cases += count_tag($0, "<testcase")
            skipped += count_tag($0, "<skipped")
        }
        END { printf "%d %d\n", cases + 0, skipped + 0 }
    '
}

verify_swift_suite_execution_evidence() {
    evidence_package=$1
    evidence_xunit=$2
    evidence_log=$3
    evidence_counts=$(swift_suite_xunit_tag_counts "$evidence_xunit")
    evidence_xctest_passed=$(grep -c "^Test Case '.*' passed" "$evidence_log" 2>/dev/null || true)
    # The counts are numeric fields, deliberately word split here.
    # shellcheck disable=SC2086
    set -- $evidence_counts
    evidence_cases=${1:-0}
    evidence_skipped=${2:-0}
    if [ "$evidence_xctest_passed" -eq 0 ] &&
        { [ "$evidence_cases" -eq 0 ] || [ "$evidence_cases" -le "$evidence_skipped" ]; }; then
        echo "swift suite $evidence_package: swift test exited green with no non-skipped test-case execution evidence ($evidence_xctest_passed XCTest pass line(s), $evidence_cases xUnit test case(s), $evidence_skipped skipped)" >&2
        return 1
    fi
    return 0
}

# The host SwiftPM suites are gates exactly like the scripts below: a
# failing test target is the failure of that package's evidence, never a
# reason the remaining packages lose theirs. The failure record names the
# package path the invocation ran so the summary identifies the suite
# rather than a command line. A green command without non-skipped test-case
# evidence fails closed for the same reason: execution accounting is what
# makes the suite evidence rather than merely a successful build.
swift_suite_output_sequence=0
run_swift_gate() {
    gate_package=
    gate_previous=
    for gate_argument in "$@"; do
        if [ "$gate_previous" = --package-path ]; then
            gate_package=$gate_argument
        fi
        gate_previous=$gate_argument
    done
    if ! swift_suite_selected "$gate_package"; then
        return 0
    fi
    record_gate_line gate-executed "swift suite $gate_package"
    gate_sequence=$swift_suite_output_sequence
    swift_suite_output_sequence=$((swift_suite_output_sequence + 1))
    gate_xunit=$out/swift-suite-$gate_sequence.xml
    gate_log=$out/swift-suite-$gate_sequence.log
    gate_status_file=$out/swift-suite-$gate_sequence.status
    rm -f "$gate_status_file"
    # Stream the suite's merged diagnostics while keeping a copy for execution
    # accounting. POSIX shell pipeline status is tee's rather than the test
    # command's, so the subshell records the command status itself; a missing
    # or malformed status is harness breakage and fails closed rather than
    # passing as evidence.
    (
        run_swiftq "$@" --xunit-output "$gate_xunit"
        printf '%s\n' "$?" > "$gate_status_file"
    ) 2>&1 | tee "$gate_log"
    if [ ! -s "$gate_status_file" ]; then
        echo "swift suite $gate_package: swift test status accounting could not be written" >&2
        note_gate_failure "swift suite $gate_package"
        return 0
    fi
    gate_status=$(tr -d '[:space:]' < "$gate_status_file")
    case $gate_status in
        ''|*[!0-9]*)
            echo "swift suite $gate_package: swift test status accounting is malformed" >&2
            note_gate_failure "swift suite $gate_package"
            ;;
        0)
            if ! verify_swift_suite_execution_evidence "$gate_package" "$gate_xunit" "$gate_log"; then
                note_gate_failure "swift suite $gate_package"
            fi
            ;;
        *)
            note_gate_failure "swift suite $gate_package"
            ;;
    esac
    return 0
}

# The checked-in diagnostics are deliberately not executable files. Run each
# through the shell its first line names rather than depending on file modes.
run_script() {
    script=$1
    shift
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    first=$(sed -n '1p' "$script")
    case $first in
        *bash*) interpreter=bash ;;
        *) interpreter=sh ;;
    esac
    record_gate_line gate-executed "$script"
    if [ "${TARWIN_SCRIPT_QUEUE:-}" = yes ]; then
        run_swiftq "$interpreter" "$script" "$@"
    else
        "$interpreter" "$script" "$@"
    fi
    status=$?
    # 77 is the probes' own skip verdict: the host cannot execute the probe
    # (no KVM, a missing accelerator), so it is reported rather than failed.
    if [ "$status" -eq 77 ]; then
        skip_gate "$script: not run on this host (exit 77)"
        return 0
    fi
    if [ "$status" -ne 0 ] && [ "${tarwin_gate_no_record:-}" != yes ]; then
        note_gate_failure "$script"
    fi
    return "$status"
}

have() { command -v "$1" >/dev/null 2>&1; }

# Swift compiles, builds and tests are machine-wide queue work. TARWIN_SWIFTQ
# names the queue command where it is not `swiftq` on PATH; without the queue
# the host integration gates are missing harness evidence rather than runs
# that bypass the shared-machine limit.
have_swiftq() {
    if [ -n "${TARWIN_SWIFTQ:-}" ]; then
        case $TARWIN_SWIFTQ in
            */*) [ -x "$TARWIN_SWIFTQ" ] ;;
            *) have "$TARWIN_SWIFTQ" ;;
        esac
    else
        have swiftq
    fi
}

run_swiftq() {
    if [ -n "${TARWIN_SWIFTQ:-}" ]; then
        "$TARWIN_SWIFTQ" run "$@"
    else
        swiftq run "$@"
    fi
}

# Some integration scripts invoke `swift` literally. Materialize one
# temporary command of that name which makes every such invocation an
# explicit machine-wide queue job without changing the script under test.
# The queue must receive the host command's original path: naming merely
# `swift` would resolve back to this shim through the prepended PATH.
write_swift_queue_shim() {
    shim_directory=$1
    TARWIN_SWIFT_QUEUE_HOST=$(command -v swift 2>/dev/null) || return 1
    export TARWIN_SWIFT_QUEUE_HOST
    mkdir -p "$shim_directory"
    printf '%s\n' \
        '#!/bin/sh' \
        'if [ -n "${TARWIN_SWIFTQ:-}" ]; then' \
        '    exec "$TARWIN_SWIFTQ" run "$TARWIN_SWIFT_QUEUE_HOST" "$@"' \
        'else' \
        '    exec swiftq run "$TARWIN_SWIFT_QUEUE_HOST" "$@"' \
        'fi' >"$shim_directory/swift"
    chmod +x "$shim_directory/swift"
}

# LLVM's inspection and object tools are machine-local harness equipment.
# Xcode keeps some of them out of PATH and Homebrew's LLVM formula does not
# link every one into PATH either. Discover both forms without naming a
# machine-specific install root; a host with neither reports the probe as
# missing harness evidence instead of failing the kernel object under test.
llvm_tool() {
    tool=$1
    if have "$tool"; then
        return 0
    fi
    if have xcrun && xcrun -f "$tool" >/dev/null 2>&1; then
        shimdir=$out/llvm-shims
        mkdir -p "$shimdir"
        if [ ! -x "$shimdir/$tool" ]; then
            printf '%s\n' '#!/bin/sh' "exec xcrun $tool \"\$@\"" >"$shimdir/$tool"
            chmod +x "$shimdir/$tool"
        fi
        PATH="$shimdir:$PATH"
        export PATH
        return 0
    fi
    if have brew; then
        llvm_prefix=$(brew --prefix llvm 2>/dev/null || true)
        if [ -n "$llvm_prefix" ] && [ -x "$llvm_prefix/bin/$tool" ]; then
            PATH="$llvm_prefix/bin:$PATH"
            export PATH
            return 0
        fi
    fi
    return 1
}

# Execution probes report a machine-feature boundary in band: the probe
# cannot publish architectural performance monitoring, a vector extension,
# control-flow enforcement or another processor facility on this emulator,
# so it prints `<probe>: NOT RUN` and exits zero. Zero alone is not evidence:
# without accounting that line the gate would read as a passed probe even
# though the machine contract never executed. Capture each probe's output,
# replay it unchanged, and record the whole-probe boundary form as missing
# harness evidence. The match is deliberately the label form immediately
# after the colon rather than any `NOT RUN` substring: several probes print
# partial optional-boundary lines after positive evidence (for example a KVM
# half or an optional wake form), and those lines must not erase the evidence
# the probe did produce. The summary can then carry both the executed probe
# and its missing-equipment record, exactly as it already does for a gate
# whose equipment probe is missing.
run_probe_script_accounted() {
    probe_runner=$1
    script=$2
    shift 2
    if ! probe_log=$(mktemp "$out/probe-output.XXXXXX"); then
        echo "platform-tests.sh: cannot create probe output accounting for $script" >&2
        note_gate_failure "$script (probe output accounting)"
        return 1
    fi
    "$probe_runner" "$script" "$@" >"$probe_log" 2>&1
    probe_status=$?
    cat "$probe_log"
    if [ "$probe_status" -eq 0 ] &&
        grep -Eq '^[[:space:]]*[^:]{1,160}: NOT RUN([,() ]|$)' "$probe_log"; then
        skip_gate "$script: not run on this host (the probe reported NOT RUN; its output names the absent machine equipment or feature)"
    fi
    return "$probe_status"
}

# Every execution probe boots its kernel image under one ISA's QEMU system
# emulator. The emulator is machine-local harness equipment: a host without
# it cannot execute the probe at all, so the probe is reported rather than
# failed, exactly the verdict a probe itself gives for a processor feature
# the machine lacks. `timeout` is the probes' own watchdog and equally
# machine-local (GNU coreutils or a BSD port).
run_probe() {
    qemu=$1
    script=$2
    shift 2
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    if ! have "$qemu" || ! have timeout; then
        skip_gate "$script: not run on this host ($qemu or timeout is not on PATH)"
        return 0
    fi
    run_probe_script_accounted run_script "$script" "$@"
}

# Machine-code gates and execution probes compile production Swift for
# freestanding targets with whatever `swiftc` their build script finds. That
# compiler is part of the machine-local harness: a host Swift installation
# without the embedded standard library of the target cannot produce evidence,
# so capability is probed here instead of misreporting the kernel check as
# failed. For Embedded Swift execution, generated shims give each probe's
# literal tool lookups the selected compiler and its companions;
# toolchain-manager proxies and split LLVM installations are resolved once
# below.
embedded_capability_aarch64=
embedded_capability_x64=
embedded_capability_rv64=

# The result is cached per target: one compiler either carries that target's
# embedded standard library or it does not, and dozens of execution probes
# need the same answer.
embedded_swift_capable() {
    target=$1
    if ! any_script_gate_selected; then
        return 1
    fi
    case $target in
        aarch64-none-none-elf) capability=$embedded_capability_aarch64 ;;
        x86_64-unknown-none-elf) capability=$embedded_capability_x64 ;;
        riscv64-none-none-eabi) capability=$embedded_capability_rv64 ;;
        *) return 1 ;;
    esac
    if [ -z "$capability" ]; then
        compiler=${EMBEDDED_SWIFTC:-swiftc}
        compiler_path=$(command -v "$compiler" 2>/dev/null || true)
        capability=no
        if [ -n "$compiler_path" ] && have_swiftq; then
            probe_source=$out/embedded-capability.swift
            if [ ! -f "$probe_source" ]; then
                printf '%s\n' 'func tarwinEmbeddedCapabilityProbe() {}' >"$probe_source"
            fi
            probe_object=$out/embedded-capability-$target.o
            if run_swiftq "$compiler_path" -wmo -target "$target" \
                -enable-experimental-feature Embedded \
                -enable-experimental-feature Extern \
                -enable-experimental-feature RawLayout \
                -enable-experimental-feature Volatile \
                -enable-builtin-module -no-allocations -parse-as-library \
                -emit-object -o "$probe_object" "$probe_source" >/dev/null 2>&1; then
                capability=yes
            fi
        fi
        case $target in
            aarch64-none-none-elf) embedded_capability_aarch64=$capability ;;
            x86_64-unknown-none-elf) embedded_capability_x64=$capability ;;
            riscv64-none-none-eabi) embedded_capability_rv64=$capability ;;
        esac
    fi
    [ "$capability" = yes ]
}

# Some execution harnesses require a bin directory carrying the compiler's
# companions (`swift`, `clang`, `ld.lld` and the LLVM object tools)
# beside `swiftc`. A toolchain manager commonly makes `swiftc` a proxy
# instead, and Xcode does not carry `ld.lld` beside its Clang at all.
# Resolve the compiler's own toolchain and the host's LLVM tools once,
# then materialize ordinary executable shims in the harness temporary
# directory; no probe has to know which toolchain manager or LLVM
# installation the host uses.
embedded_toolchain_state=
embedded_toolchain_dir=
embedded_toolchain_swift=
embedded_toolchain_swiftc=
embedded_toolchain_clang=
embedded_toolchain_ld_lld=
embedded_toolchain_lld_link=
embedded_toolchain_llvm_nm=
embedded_toolchain_llvm_objcopy=
embedded_toolchain_llvm_objdump=

embedded_toolchain() {
    if [ -z "$embedded_toolchain_state" ] && ! any_script_gate_selected; then
        embedded_toolchain_state=no
    fi
    if [ -z "$embedded_toolchain_state" ]; then
        embedded_toolchain_state=no
        compiler=${EMBEDDED_SWIFTC:-swiftc}
        compiler_path=$(command -v "$compiler" 2>/dev/null || true)
        if [ -n "$compiler_path" ]; then
            compiler_bin=$(CDPATH= cd -- "$(dirname -- "$compiler_path")" && pwd)
            toolchain_bin=$compiler_bin
            resources=$("$compiler_path" -print-target-info 2>/dev/null | sed -n 's/.*"runtimeResourcePath": "\(.*\)".*/\1/p')
            if [ -n "$resources" ] && [ -x "$resources/../../bin/swiftc" ]; then
                toolchain_bin=$(CDPATH= cd -- "$resources/../../bin" && pwd)
            fi
            embedded_toolchain_swiftc=$compiler_path
            embedded_toolchain_swift=$toolchain_bin/swift
            if [ ! -x "$embedded_toolchain_swift" ]; then
                embedded_toolchain_swift=$(command -v swift 2>/dev/null || true)
            fi
            embedded_toolchain_clang=$toolchain_bin/clang
            if [ ! -x "$embedded_toolchain_clang" ]; then
                embedded_toolchain_clang=
                if llvm_tool clang; then
                    embedded_toolchain_clang=$(command -v clang 2>/dev/null || true)
                fi
            fi
            embedded_toolchain_ld_lld=$toolchain_bin/ld.lld
            if [ ! -x "$embedded_toolchain_ld_lld" ]; then
                embedded_toolchain_ld_lld=
                if llvm_tool ld.lld; then
                    embedded_toolchain_ld_lld=$(command -v ld.lld 2>/dev/null || true)
                fi
            fi
            embedded_toolchain_lld_link=$toolchain_bin/lld-link
            if [ ! -x "$embedded_toolchain_lld_link" ]; then
                embedded_toolchain_lld_link=
                if llvm_tool lld-link; then
                    embedded_toolchain_lld_link=$(command -v lld-link 2>/dev/null || true)
                fi
            fi
            embedded_toolchain_llvm_nm=$toolchain_bin/llvm-nm
            if [ ! -x "$embedded_toolchain_llvm_nm" ]; then
                embedded_toolchain_llvm_nm=
                if llvm_tool llvm-nm; then
                    embedded_toolchain_llvm_nm=$(command -v llvm-nm 2>/dev/null || true)
                fi
            fi
            embedded_toolchain_llvm_objcopy=$toolchain_bin/llvm-objcopy
            if [ ! -x "$embedded_toolchain_llvm_objcopy" ]; then
                embedded_toolchain_llvm_objcopy=
                if llvm_tool llvm-objcopy; then
                    embedded_toolchain_llvm_objcopy=$(command -v llvm-objcopy 2>/dev/null || true)
                fi
            fi
            embedded_toolchain_llvm_objdump=$toolchain_bin/llvm-objdump
            if [ ! -x "$embedded_toolchain_llvm_objdump" ]; then
                embedded_toolchain_llvm_objdump=
                if llvm_tool llvm-objdump; then
                    embedded_toolchain_llvm_objdump=$(command -v llvm-objdump 2>/dev/null || true)
                fi
            fi
            if [ -n "$embedded_toolchain_swift" ] && [ -n "$embedded_toolchain_swiftc" ] &&
                [ -n "$embedded_toolchain_clang" ] && [ -n "$embedded_toolchain_ld_lld" ]; then
                shimdir=$out/embedded-toolchain-shims
                mkdir -p "$shimdir"
                printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_TOOLCHAIN_SWIFT" "$@"' >"$shimdir/swift"
                printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC" "$@"' >"$shimdir/swiftc"
                printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_TOOLCHAIN_CLANG" "$@"' >"$shimdir/clang"
                printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD" "$@"' >"$shimdir/ld.lld"
                chmod +x "$shimdir/swift" "$shimdir/swiftc" "$shimdir/clang" "$shimdir/ld.lld"
                if [ -n "$embedded_toolchain_lld_link" ]; then
                    printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_TOOLCHAIN_LLD_LINK" "$@"' >"$shimdir/lld-link"
                    chmod +x "$shimdir/lld-link"
                fi
                if [ -n "$embedded_toolchain_llvm_nm" ]; then
                    printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM" "$@"' >"$shimdir/llvm-nm"
                    chmod +x "$shimdir/llvm-nm"
                fi
                if [ -n "$embedded_toolchain_llvm_objcopy" ]; then
                    printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY" "$@"' >"$shimdir/llvm-objcopy"
                    chmod +x "$shimdir/llvm-objcopy"
                fi
                if [ -n "$embedded_toolchain_llvm_objdump" ]; then
                    printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP" "$@"' >"$shimdir/llvm-objdump"
                    chmod +x "$shimdir/llvm-objdump"
                fi
                embedded_toolchain_dir=$shimdir
                embedded_toolchain_state=yes
            fi
        fi
    fi
    [ "$embedded_toolchain_state" = yes ]
}

# Execution probes that compile through tools looked up on PATH need each
# compiler, assembler, linker and object-tool invocation admitted to the
# machine-wide queue without queueing the emulator time those compiles
# prepare. These shims resolve back to the real embedded toolchain through
# the environment run_script_embedded exports; TARWIN_EMBEDDED_COMPILE_QUEUE
# selects them only for probes whose scripts do not queue their compiles
# themselves.
embedded_queue_dir=
write_embedded_queue_shim() {
    printf '%s\n' '#!/bin/sh' \
        "exec \"\${TARWIN_SWIFTQ:-swiftq}\" run \"\$$2\" \"\$@\"" >"$embedded_queue_dir/$1"
    chmod +x "$embedded_queue_dir/$1"
}

write_embedded_queue_shims() {
    if [ -z "$embedded_queue_dir" ]; then
        embedded_queue_dir=$out/embedded-compile-queue-shims
        mkdir -p "$embedded_queue_dir"
        write_embedded_queue_shim swift TARWIN_EMBEDDED_TOOLCHAIN_SWIFT
        write_embedded_queue_shim swiftc TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC
        write_embedded_queue_shim clang TARWIN_EMBEDDED_TOOLCHAIN_CLANG
        write_embedded_queue_shim ld.lld TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD
        if [ -n "$embedded_toolchain_lld_link" ]; then
            write_embedded_queue_shim lld-link TARWIN_EMBEDDED_TOOLCHAIN_LLD_LINK
        fi
        if [ -n "$embedded_toolchain_llvm_nm" ]; then
            write_embedded_queue_shim llvm-nm TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM
        fi
        if [ -n "$embedded_toolchain_llvm_objcopy" ]; then
            write_embedded_queue_shim llvm-objcopy TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY
        fi
        if [ -n "$embedded_toolchain_llvm_objdump" ]; then
            write_embedded_queue_shim llvm-objdump TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP
        fi
    fi
}

run_script_embedded() {
    script=$1
    shift
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    compiler=${EMBEDDED_SWIFTC:-swiftc}
    compiler_path=$(command -v "$compiler" 2>/dev/null || true)
    host_swiftc=$(command -v swiftc 2>/dev/null || true)
    if embedded_toolchain; then
        embedded_script_swiftc=$embedded_toolchain_swiftc
        embedded_script_path=$embedded_toolchain_dir
        if [ "${TARWIN_EMBEDDED_COMPILE_QUEUE:-}" = yes ]; then
            write_embedded_queue_shims
            embedded_script_swiftc=$embedded_queue_dir/swiftc
            embedded_script_path=$embedded_queue_dir:$embedded_toolchain_dir
        fi
        ( # Many execution probes derive their whole tool bin from
          # EMBEDDED_SWIFTC — bin=$(dirname "$EMBEDDED_SWIFTC"), then explicit
          # $bin/swiftc, $bin/clang, $bin/ld.lld, $bin/lld-link and
          # $bin/llvm-objcopy invocations — and hard-require the variable with
          # ${EMBEDDED_SWIFTC:?}. Both shim directories the harness
          # materializes are exactly such a bin: every companion tool sits
          # beside the swiftc shim, so the probes' flat lookups resolve in
          # either mode. Export the variable unconditionally rather than only
          # in compile-queue mode: without it a host whose default swiftc is
          # embedded-capable but whose operator never set the variable —
          # the host best equipped to produce the probe's evidence — watched
          # every such probe die on its own :? guard, and the gate recorded
          # a false failure of the tree under test for what was harness
          # provisioning the harness itself had already resolved. In
          # compile-queue mode the bin is the queue shim directory, so the
          # explicit $bin/swiftc, clang and linker invocations are queued
          # exactly like the literal tool lookups on PATH; otherwise it is
          # the toolchain shim directory, whose companions exec the real
          # resolved tools.
          if [ "${TARWIN_EMBEDDED_COMPILE_QUEUE:-}" = yes ]; then
              export EMBEDDED_SWIFTC="$embedded_script_swiftc"
          else
              export EMBEDDED_SWIFTC="$embedded_toolchain_dir/swiftc"
          fi
          export TARWIN_EMBEDDED_SWIFTC="$embedded_script_swiftc"
          export TARWIN_EMBEDDED_TOOLCHAIN_SWIFT="$embedded_toolchain_swift"
          export TARWIN_EMBEDDED_TOOLCHAIN_SWIFTC="$embedded_toolchain_swiftc"
          export TARWIN_EMBEDDED_TOOLCHAIN_CLANG="$embedded_toolchain_clang"
          export TARWIN_EMBEDDED_TOOLCHAIN_LD_LLD="$embedded_toolchain_ld_lld"
          export TARWIN_EMBEDDED_TOOLCHAIN_LLD_LINK="$embedded_toolchain_lld_link"
          export TARWIN_EMBEDDED_TOOLCHAIN_LLVM_NM="$embedded_toolchain_llvm_nm"
          export TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJCOPY="$embedded_toolchain_llvm_objcopy"
          export TARWIN_EMBEDDED_TOOLCHAIN_LLVM_OBJDUMP="$embedded_toolchain_llvm_objdump"
          PATH="$embedded_script_path:$PATH"
          export PATH
          if [ -z "${SWIFT_TOOLCHAIN:-}" ]; then export SWIFT_TOOLCHAIN="$embedded_toolchain_dir"; fi
          run_script "$script" "$@" )
        return "$?"
    fi
    if [ "$compiler_path" = "$host_swiftc" ]; then
        run_script "$script" "$@"
        return "$?"
    fi
    shimdir=$out/embedded-swift-shims
    mkdir -p "$shimdir"
    printf '%s\n' '#!/bin/sh' 'exec "$TARWIN_EMBEDDED_SWIFTC" "$@"' >"$shimdir/swiftc"
    chmod +x "$shimdir/swiftc"
    compiler_bin=$(CDPATH= cd -- "$(dirname -- "$compiler_path")" && pwd)
    ( export TARWIN_EMBEDDED_SWIFTC="$compiler_path" PATH="$shimdir:$compiler_bin:$PATH"
      if [ -z "${SWIFT_TOOLCHAIN:-}" ]; then export SWIFT_TOOLCHAIN="$compiler_bin"; fi
      run_script "$script" "$@" )
}

run_embedded_probe() {
    qemu=$1
    script=$2
    target=$3
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    if ! have_swiftq; then
        skip_gate "$script: not run on this host (the swiftq compile queue is not available)"
        return 0
    fi
    if ! have "$qemu" || ! have timeout; then
        skip_gate "$script: not run on this host ($qemu or timeout is not on PATH)"
        return 0
    fi
    if ! embedded_swift_capable "$target"; then
        skip_gate "$script: not run on this host (swiftc cannot compile Embedded Swift for $target)"
        return 0
    fi
    run_probe_script_accounted run_script_embedded "$script"
}

# A compile-time kernel-profile or embedded-code gate is not parameterized by
# ISA: it either compiles every target its script inspects or produces no
# evidence. Require all of those targets before running it.
#
# Most of these gates predate per-compiler queueing inside their package and
# invoke swiftc, clang or ld.lld directly. Their whole process is compile
# work, so run that process as one queued job rather than letting its nested
# compiler invocations bypass the machine-wide limit. A gate that already
# knows the compile queue must not be wrapped again: its individual compiler
# jobs are queued by the gate itself and a wrapper would nest queue waits.
script_queues_compiles() {
    # Mentions in comments are prose, not queueing evidence. Treat any
    # remaining queue reference as queue-aware: a false positive only leaves
    # that gate's own arrangement unchanged, while wrapping a gate whose
    # helper already queues would nest one queue wait inside another.
    sed -n '/^[[:space:]]*#/!p' "$1" | grep -Eiq 'swiftq'
}

# The host compile-only analogue of the embedded gate wrapper below. Do not
# use this for a probe that boots or measures a machine after compiling:
# queue time is for the compile work, not the execution it prepares.
run_compile_script() {
    script=$1
    shift
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    if ! have_swiftq; then
        skip_gate "$script: not run on this host (the swiftq compile queue is not available)"
        return 0
    fi
    if script_queues_compiles "$script"; then
        run_script "$script" "$@"
    else
        ( export TARWIN_SCRIPT_QUEUE=yes; run_script "$script" "$@" )
    fi
}

run_embedded_script() {
    script=$1
    shift
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    if ! have_swiftq; then
        skip_gate "$script: not run on this host (the swiftq compile queue is not available)"
        return 0
    fi
    embedded_missing_targets=""
    for embedded_target in "$@"; do
        if ! embedded_swift_capable "$embedded_target"; then
            embedded_missing_targets="$embedded_missing_targets $embedded_target"
        fi
    done
    if [ -n "$embedded_missing_targets" ]; then
        skip_gate "$script: not run on this host (swiftc cannot compile Embedded Swift for$embedded_missing_targets)"
        return 0
    fi
    if script_queues_compiles "$script"; then
        run_script_embedded "$script"
    else
        ( export TARWIN_SCRIPT_QUEUE=yes; run_script_embedded "$script" )
    fi
}

# Several execution probes take the architectures to run as arguments and
# default to all three; run each on the ISAs this host's emulators cover
# rather than failing the run on the first missing machine.
guest_archs=""
if have qemu-system-aarch64; then guest_archs="$guest_archs aarch64"; fi
if have qemu-system-x86_64; then guest_archs="$guest_archs x64"; fi
if have qemu-system-riscv64; then guest_archs="$guest_archs rv64"; fi
guest_archs=${guest_archs# }

run_multiarch_probe() {
    script=$1
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    if [ -z "$guest_archs" ] || ! have timeout; then
        skip_gate "$script: not run on this host (no QEMU system emulator or timeout is on PATH)"
        return 0
    fi
    # The architecture list is a deliberate word split: one argument per ISA.
    # shellcheck disable=SC2086
    run_script "$script" $guest_archs
}

# Select the ISAs whose Embedded Swift target this host's compiler carries.
# The selected and missing lists both start with no leading space; the missing
# list is also convenient in diagnostics when it is nonempty.
select_embedded_archs() {
    embedded_selected_archs=""
    embedded_missing_archs=""
    for embedded_arch in "$@"; do
        case $embedded_arch in
            aarch64) embedded_target=aarch64-none-none-elf ;;
            x64) embedded_target=x86_64-unknown-none-elf ;;
            rv64) embedded_target=riscv64-none-none-eabi ;;
            *) continue ;;
        esac
        if embedded_swift_capable "$embedded_target"; then
            embedded_selected_archs="$embedded_selected_archs $embedded_arch"
        else
            embedded_missing_archs="$embedded_missing_archs $embedded_arch"
        fi
    done
    embedded_selected_archs=${embedded_selected_archs# }
    embedded_missing_archs=${embedded_missing_archs# }
}

# The multi-architecture execution probes compile each ISA's kernel image in
# Embedded Swift. Give each ISA its target's capability verdict independently:
# a toolchain that carries one embedded target but not another still produces
# the evidence it can, and the absent ISAs are reported as harness absence.
run_embedded_multiarch_probe() {
    script=$1
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    if [ -z "$guest_archs" ] || ! have timeout; then
        skip_gate "$script: not run on this host (no QEMU system emulator or timeout is on PATH)"
        return 0
    fi
    # The architecture list is a deliberate word split: one argument per ISA.
    # shellcheck disable=SC2086
    select_embedded_archs $guest_archs
    embedded_archs=$embedded_selected_archs
    embedded_missing=$embedded_missing_archs
    if [ -n "$embedded_missing" ]; then
        embedded_missing=" $embedded_missing"
    fi
    if [ -z "$embedded_archs" ]; then
        skip_gate "$script: not run on this host (swiftc cannot compile Embedded Swift for any available ISA)"
        return 0
    fi
    if [ -n "$embedded_missing" ]; then
        skip_gate "$script: not run for$embedded_missing on this host (swiftc cannot compile that ISA's Embedded Swift target)"
    fi
    # The architecture list is a deliberate word split: one argument per ISA.
    # shellcheck disable=SC2086
    run_script_embedded "$script" $embedded_archs
}

# Harness integrity preflight. Every literal script path the invocations
# below name is part of the same commit as this harness: a probe, gate or
# check renamed or removed in its own package without the harness following
# is harness breakage, not a verdict of the kernel under test. Report every
# missing reference up front so the gap reads as what it is — including on a
# case-sensitive host, where a reference whose letter case no longer matches
# the tree is missing even though a case-insensitive host still runs it. The
# diagnostic is a warning rather than a failure: a host missing the probe's
# emulator or toolchain never executes the script either way, and the probes
# that do execute still fail their own invocation when the file is gone.
harness_missing=
for harness_reference in $(grep -o '\$root/[A-Za-z0-9_./+-]*\.sh' "$0" | sort -u); do
    harness_path=${harness_reference#\$root/}
    if [ ! -f "$root/$harness_path" ]; then
        harness_missing="$harness_missing $harness_path"
    fi
done
if [ -n "$harness_missing" ]; then
    echo "platform-tests.sh: harness reference(s) missing from the tree (renamed or removed in their package):" >&2
    for harness_path in $harness_missing; do
        echo "  $harness_path" >&2
    done
fi

# Harness coverage audit. The preflight proves every reference this harness
# names still exists in the tree; the converse direction matters as much. A
# probe, gate or host suite added in its own package without this root gate
# following never produces evidence anywhere, because no other runner
# executes tree-wide integration. Scan the tree for the two kinds of entry
# point this harness exists to wire — the executable scripts (every run.sh,
# check*.sh and *-tests.sh, the names the probes and gates below carry) and
# the Swift packages carrying a test target, whose suites no dependency
# build ever runs — and report each one the harness never names. The suite
# scan also covers the adjacent integration roots this gate deliberately
# enters outside the Tarwin tree: NativeDriverKit, LibTessera's Tarwin
# backend and the Tessera boot compositions. As with
# the preflight the diagnostic is a warning rather than a failure: the
# scripts and suites already wired still execute and fail on their own
# verdicts, and a host missing their emulators or toolchains never reaches
# them either way. The scan matches case-insensitively: on a host whose
# filesystem folds letter case the one file may surface under two spellings,
# and neither spelling is a second entry point.
#
# The indirect list names the entry points this harness deliberately never
# invokes itself, because another wired script drives each one. tarboot's
# QEMU machine drivers are parameterized by manufactured boot sets, enrolled
# roots and TPM state no caller of this gate could invent; the section 6
# matrix boots them through the end-to-end scenarios. The end-to-end runner
# and its per-area host-suite entries are the matrix's own rows, driven as
# one matrix on one tree snapshot by boot-tests.sh below rather than row by
# row here. The conformance entry-assembly wrapper runs the three
# per-architecture diagnostics this gate already wires individually. The
# whole-link general-register checks need a linked kernel image their caller
# supplies: each architecture's wired kernel-profile gate and floating-point
# probe runs its own. The hypervisor stage-two harness is the shared support
# of the per-ISA stage-two probes wired below, never a probe itself. The
# block QoS duplicate inside the test-target directory is the wired embedded
# compile gate of the same package copied one directory deeper, surfaced by
# case-folding workspace materialization rather than a second gate. The
# rv64 conformance driver is the one inversion of the pattern: no wired
# script drives it, yet it carries no evidence of its own either, because
# it is the package-local parallel aggregate of exactly the rv64 compile,
# assembly-link, kernel-profile and stack-depth gates and bare-metal probes
# this harness already wires individually. Invoking it here would boot every
# rv64 machine a second time for the same verdicts, so it is a developer's
# package entry point rather than a root integration gate.
coverage_indirect='
tarboot/soc/qemu/run.sh
tarboot/uefi/qemu/run.sh
conformance/e2e/run.sh
conformance/e2e/check-composition-boundaries.sh
conformance/e2e/check-section6-boot-chain.sh
conformance/e2e/check-section6-probes.sh
conformance/e2e/check-section6-scenarios.sh
conformance/e2e/check-w0-boundaries.sh
conformance/check-entry-assembly.sh
tarwin-arch-aarch64/tests/check-image-general-registers.sh
tarwin-arch-rv64/tests/check-image-general-registers.sh
tarwin-arch-x64/tests/check-image-general-registers.sh
tarwin-arch-rv64/tests/check-conformance.sh
tarwin-hv/tests/StageTwoHarness/run.sh
tarwin-block/qos/tests/check-embedded.sh
'
# The same list for Swift suites: the hosted end-to-end composition and the
# TRFS external-reference conformance carry their own environment, fixture
# and reference preparation, so the gate wires each one's wrapper script —
# conformance/hosted-e2e/check.sh and trfs/external-reference/run.sh — and
# the wrapper runs the package's suite under that preparation rather than
# the gate invoking swift test on the bare package.
coverage_indirect_suites='
conformance/hosted-e2e
trfs/external-reference
'
coverage_audit_selected=yes
if ! gate_selected "platform integration coverage audit"; then
    coverage_audit_selected=
    note_gate_deselected "platform integration coverage audit"
fi
if [ -n "$coverage_audit_selected" ]; then
coverage_harness=$out/coverage-harness
# Only the harness's own invocations wire an entry point, so the text the
# scan matches against drops whole-line comments rather than letting a
# mention in prose — including this audit's own documentation — pass for
# wiring.
grep -v '^[[:space:]]*#' "$0" | tr 'A-Z' 'a-z' > "$coverage_harness"
coverage_indirect_file=$out/coverage-indirect
printf '%s\n' "$coverage_indirect" | tr 'A-Z' 'a-z' > "$coverage_indirect_file"
coverage_indirect_suites_file=$out/coverage-indirect-suites
printf '%s\n' "$coverage_indirect_suites" | tr 'A-Z' 'a-z' > "$coverage_indirect_suites_file"
# The package-list loops are suite wiring only because their bodies invoke
# `swift test` once per entry. Extract exactly those entries instead of
# treating every path-shaped word in the harness as evidence: an embedded
# compile gate, a skip diagnostic or prose-like shell data mentioning a
# package never executes its tests. A loop counts only while its body still
# carries the `run_swift_gate swift test` invocation; deleting that
# invocation makes every entry in the loop unwired again.
coverage_suite_loops=$out/coverage-suite-loops
awk '
    /^[[:space:]]*#/ { next }
    {
        trimmed=$0
        sub(/^[[:space:]]+/, "", trimmed)
        sub(/[[:space:]]+$/, "", trimmed)
    }
    state == 0 {
        if (trimmed ~ /^for[[:space:]]+(driver|kernel|unit|hosted|conformance|macos)_package[[:space:]]+in[[:space:]]*\\$/) {
            state=1; entries=""; body_tests=0
        }
        next
    }
    state == 1 {
        if (trimmed == "do") { state=2; next }
        if (trimmed == "") next
        sub(/\\[[:space:]]*$/, "", trimmed)
        split(trimmed, words, /[[:space:]]+/)
        entry=words[1]
        sub(/:.*/, "", entry)
        if (entry != "") entries=entries entry "\n"
        next
    }
    state == 2 {
        if (trimmed ~ /run_swift_gate[[:space:]]+swift[[:space:]]+test/) body_tests=1
        if (trimmed == "done") {
            if (body_tests) printf "%s", entries
            state=0
        }
        next
    }
' "$0" | tr 'A-Z' 'a-z' > "$coverage_suite_loops"
coverage_unwired_scripts=$out/coverage-unwired-scripts
coverage_unwired_suites=$out/coverage-unwired-suites
: > "$coverage_unwired_scripts"
: > "$coverage_unwired_suites"
# A path is wired when the harness text carries it as a whole reference: the
# character after it is never a path continuation, so tarwin-mm/calls wired
# on its own cannot pass tarwin-mm off as covered. The character before it
# may be a slash, because a direct invocation names the path through $root;
# the tree has no two entry points whose relative paths suffix one another,
# so that admission cannot pass one entry point's wiring off as another's.
# Dots and plus signs are the expression metacharacters the tree's paths
# carry, so escape them for the boundary match.
coverage_wired() {
    coverage_pattern=$(printf '%s' "$1" | sed 's/[.+]/\\&/g')
    grep -Eq "(^|[^a-z0-9_.+-])$coverage_pattern([^a-z0-9_./+-]|$)" "$coverage_harness"
}

# A suite is wired only by a package test invocation, never by a mere
# mention or a build whose dependency products never execute the tests. In
# particular NativeDriverKit's deployment-floor probe names its Package.swift
# whether or not the suite is ever run. Direct invocations match the
# invocation itself; loop invocations match the extracted entry list above,
# whose entries survive only while the loop body invokes `swift test`.
coverage_wired_suite() {
    coverage_pattern=$(printf '%s' "$1" | sed 's/[.+]/\\&/g')
    if grep -Eq -- "swift[[:space:]]+test[[:space:]].*--package-path(=|[[:space:]])[\"']?[^[:space:]\"']*$coverage_pattern([^a-z0-9_./+-]|$)" "$coverage_harness"; then
        return 0
    fi
    grep -Fxq "$1" "$coverage_suite_loops"
}
find "$root" -type f \( -name run.sh -o -name 'check*.sh' -o -name '*-tests.sh' \) -print |
    awk -v root="$root/" '
        index($0, root) == 1 {
            path = substr($0, length(root) + 1)
            if (!seen[tolower(path)]++) print path
        }
    ' | sort | while IFS= read -r coverage_script; do
        [ "$coverage_script" = platform-tests.sh ] && continue
        coverage_key=$(printf '%s' "$coverage_script" | tr 'A-Z' 'a-z')
        if grep -Fxq "$coverage_key" "$coverage_indirect_file"; then continue; fi
        if coverage_wired "$coverage_key"; then continue; fi
        printf '%s\n' "$coverage_script" >> "$coverage_unwired_scripts"
    done
find "$root" -type f -name Package.swift -print |
    awk -v root="$root/" '
        index($0, root) == 1 {
            path = substr($0, length(root) + 1)
            sub(/\/Package\.swift$/, "", path)
            if (!seen[tolower(path)]++) print path
        }
    ' | sort | while IFS= read -r coverage_package; do
        if ! grep -q 'testTarget' "$root/$coverage_package/Package.swift" 2>/dev/null; then continue; fi
        coverage_key=$(printf '%s' "$coverage_package" | tr 'A-Z' 'a-z')
        if grep -Fxq "$coverage_key" "$coverage_indirect_suites_file"; then continue; fi
        if coverage_wired_suite "$coverage_key"; then continue; fi
        printf '%s\n' "$coverage_package" >> "$coverage_unwired_suites"
    done
# The adjacent suites are rooted outside the Tarwin tree, so scan each root
# separately and key it by the same relative spelling the invocations below
# use through `$root`. devicekit is itself the package root; libtessera and
# tessera/build carry one package in each subdirectory beneath them.
for coverage_integration_root in ../devicekit ../libtessera ../tessera/build; do
    coverage_scan=$root/$coverage_integration_root
    [ -d "$coverage_scan" ] || continue
    find "$coverage_scan" -type f -name Package.swift -print |
        awk -v root="$coverage_scan/" '
            index($0, root) == 1 {
                path = substr($0, length(root) + 1)
                if (!seen[tolower(path)]++) print $0
            }
        ' | sort | while IFS= read -r coverage_manifest; do
            coverage_path=${coverage_manifest#$coverage_scan/}
            case $coverage_path in
                Package.swift) coverage_package= ;;
                */Package.swift) coverage_package=${coverage_path%/Package.swift} ;;
                *) continue ;;
            esac
            if ! grep -q 'testTarget' "$coverage_manifest" 2>/dev/null; then continue; fi
            if [ -n "$coverage_package" ]; then
                coverage_package=$coverage_integration_root/$coverage_package
            else
                coverage_package=$coverage_integration_root
            fi
            coverage_key=$(printf '%s' "$coverage_package" | tr 'A-Z' 'a-z')
            if grep -Fxq "$coverage_key" "$coverage_indirect_suites_file"; then continue; fi
            if coverage_wired_suite "$coverage_key"; then continue; fi
            printf '%s\n' "$coverage_package" >> "$coverage_unwired_suites"
        done
done
# Coverage is a harness gate in its own right: an entry point added in a
# package without this root gate following is missing integration evidence,
# not a warning the run may ignore. The audit executes on every host because
# it is a property of the tree rather than of machine-local equipment.
record_gate_line gate-executed "platform integration coverage audit"
if [ -s "$coverage_unwired_scripts" ] || [ -s "$coverage_unwired_suites" ]; then
    echo "platform-tests.sh: integration entry point(s) this harness never wires (added in their package without the root gate following):" >&2
    while IFS= read -r coverage_script; do
        echo "  script: $coverage_script" >&2
    done < "$coverage_unwired_scripts"
    while IFS= read -r coverage_package; do
        echo "  suite: $coverage_package" >&2
    done < "$coverage_unwired_suites"
    note_gate_failure "platform integration coverage audit"
fi
fi

run_embedded_script "$root/kcore/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-arch-aarch64/tests/check-kernel-profile.sh" aarch64-none-none-elf
run_embedded_script "$root/tarwin-arch-x64/tests/check-kernel-profile.sh" x86_64-unknown-none-elf
run_embedded_script "$root/tarwin-arch-rv64/tests/check-kernel-profile.sh" riscv64-none-none-eabi
run_embedded_script "$root/tarwin-time/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-mm/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-sched/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-sync/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-ipc/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-object/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-syscall/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-net/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-panic/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-panic/faults/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
if ! select_gate_group "$root/tarwin-panic/recovery/check-embedded.sh"; then
    :
elif embedded_toolchain && [ -n "$embedded_toolchain_llvm_nm" ]; then
    run_embedded_script "$root/tarwin-panic/recovery/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
else
    skip_gate "recovery embedded compile and link: not run on this host (no complete swift, swiftc, clang, ld.lld and llvm-nm toolchain)"
fi
run_embedded_script "$root/tarwin-panic/recovery/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-device/check-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-gpu/check-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-hv/check-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
# The TRFS namespace and volume core is kernel-profile code of the same
# family: section 8.1 context discipline, unsafe invariants, the
# floating-point rule and the recursion bound on the strict-memory-safety
# SIL and the kernel objects of all three targets, with the modules it
# imports compiled only so TRFS type-checks as it does in the kernel.
run_embedded_script "$root/trfs/tests/check-kernel-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi

# The loader, power-profile and security embedded compile gates: each script
# compiles its package's production sources as Embedded Swift for all three
# kernel targets in one pass, proving the hot boundaries carry no implicit
# allocation or host-runtime dependency. They are compile-time kernel
# evidence of the same family as the kernel-profile gates above, so each
# gates on all three embedded targets. The power profiles compile the cold
# boot-time firmware interpretation and policy machinery through nice. The
# loader gates prove the complete core module with one concrete use of every
# generic piece of the core, then the split linking, memory and kernel-join
# modules the boot image composition actually links.
run_embedded_script "$root/tarwin-loader/check-loader-core-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-loader/linking/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-loader/loader-memory/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-loader/loader-kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-security/check-crypto-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-security/check-keys-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-security/check-revocation-wire-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-security/check-security-core-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
# The hardware entropy adapters are the architectural leaves of the security
# entropy source: they exist only in a kernel image, so their no-allocation
# compile evidence stands beside the portable security-core objects above.
run_embedded_script "$root/tarwin-security/random/check-arch-entropy-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
if have nice; then
    run_embedded_script "$root/tarwin-power/check-acpi-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/check-calls-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/check-devices-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/check-energy-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/check-firmware-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/check-policy-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
else
    skip_gate "power embedded profile gates: not run on this host (nice is not on PATH)"
fi

# The tree-wide freestanding compile gate compiles the whole kernel module
# graph in dependency order for every target in one pass: the call table,
# the architecture, memory, scheduling, object, IPC, syscall, security,
# loader, hypervisor, panic, trace, device, block, network, GPU, power and
# file-system modules, tarboot with its loader and signing halves and the
# hypervisor call fixture, each as no-allocation Embedded Swift. Where the
# kernel-profile gates above prove one package's hot boundary at a time,
# this is the integration verdict that the modules still compile together
# against the real upstream module interfaces of the tree they compose
# with. Every compile inside it is one queued job, so the gate additionally
# stands on the machine-local compile queue and nice rather than failing
# the kernel property where the harness lacks them.
if have nice && { have swiftq || [ -n "${TARWIN_SWIFTQ:-}" ]; }; then
    run_embedded_script "$root/conformance/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
else
    skip_gate "freestanding compile gate: not run on this host (nice or the swiftq compile queue is not available)"
fi

# The kernel-composition module gates. The kernel-profile gates above hold
# each package's portable hot boundary to the kernel profile; the modules
# the boot image composition actually links beside them — the kernel joins,
# memory, ring and port bindings, restart and power paths, QoS enforcement,
# revocation, attestation and the update machinery — carry each package's
# own embedded compile gate: freestanding Embedded Swift with heap
# allocation disabled for every kernel target, object-only evidence of the
# same family as the compile gates above. Every compile inside them runs
# under nice on the shared machine, so the set gates on nice once rather
# than failing the kernel property where the harness lacks it. The gates
# whose scripts inspect their compiled or linked objects with the LLVM
# binutils group behind the capability their inspection needs, resolving
# llvm-nm and llvm-objdump through the same machine-local discovery as the
# security object gates below and the compiler's own ld.lld through the
# embedded toolchain shims of run_script_embedded.
if have nice; then
    run_embedded_script "$root/tarwin-sync/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-ipc/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-ipc/kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    # Large-message copy-on-write transfers are kernel composition code
    # beside the IPC core: the gate compiles TarwinIPCLarge with the memory
    # and syscall provider modules it joins, allocation-free for every
    # kernel target, so the split composition cannot regress to host-only
    # type-checking while the core IPC objects remain freestanding.
    run_embedded_script "$root/tarwin-ipc/large/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-ipc/ring-memory/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-ipc/services/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-mm/calls/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-mm/memory-kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-mm/ports/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-sched/sched-kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-object/revoke/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-syscall/diagnostics/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-syscall/launch/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-syscall/providers/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-syscall/streams/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-syscall/work-intervals/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-security/attest/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-security/ports/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-security/security-kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-probe/probe-kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-device/device-memory/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-device/kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-device/restart-paths/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-gpu/gpu-memory/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-gpu/kmetal-driver/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-gpu/memory/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/power-kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-trace/counters/session-kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-update/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    # Task lifecycle is kernel-image composition code rather than a host-only
    # package: its gate compiles the lifecycle layer with the launch, memory,
    # security, scheduling, IPC and syscall kernel modules it joins, as
    # allocation-free Embedded Swift for every kernel target.
    run_embedded_script "$root/tarwin-task/lifecycle/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-block/qos/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    # The block layer's kernel completion-port provider joins the block
    # scheduler's port boundary to the native kernel's real port objects:
    # the same object-only compile evidence as the QoS gate beside it, over
    # every kernel module the provider itself compiles against.
    run_embedded_script "$root/tarwin-block/kernel-ports/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/log/check-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/kernel-log/check-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/tarwin-power/thermal/check-profile.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    # The object-inspecting half of the set: each gate below disassembles
    # or reads the symbols of its compiled objects, so it stands on the
    # machine-local LLVM binutils beside the compiler. A host without them
    # reports harness absence rather than failing the kernel property.
    if llvm_tool llvm-objdump; then
        # Memory reclamation and virtualization are kernel composition code
        # beside the memory-call and memory-port gates above. Their gates
        # compile the split modules with the real TarwinMM dependency and
        # disassemble the objects for the kernel-profile register and unwind
        # rules, so they stand in the object-disassembling half of this set.
        run_embedded_script "$root/tarwin-mm/reclaim/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
        run_embedded_script "$root/tarwin-mm/virt/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
        run_embedded_script "$root/tarwin-sync/advanced/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
        run_embedded_script "$root/tarwin-time/deep/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
        run_embedded_script "$root/tarwin-panic/record/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
        run_embedded_script "$root/tarwin-gpu/gpu-donation/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
        run_embedded_script "$root/tarwin-gpu/gpu-kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    else
        skip_gate "object-disassembling embedded gates: not run on this host (llvm-objdump is not available)"
    fi
    if llvm_tool llvm-nm; then
        run_embedded_script "$root/tarwin-sched/ports/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
        run_embedded_script "$root/tarwin-power/power-ports/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    else
        skip_gate "symbol-inspecting embedded gates: not run on this host (llvm-nm is not available)"
    fi
    if llvm_tool llvm-nm && llvm_tool llvm-objdump; then
        run_embedded_script "$root/tarwin-panic/faults/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    else
        skip_gate "panic faults embedded gate: not run on this host (llvm-nm or llvm-objdump is not available)"
    fi
    # The panic subsystem gate links its kernel panic entries against the
    # stack protector's runtime with the ld.lld beside the compiler, so it
    # stands on the complete embedded toolchain exactly as the recovery
    # embedded compile and link gate above does.
    if ! select_gate_group "$root/tarwin-panic/check-embedded.sh"; then
        :
    elif embedded_toolchain && [ -n "$embedded_toolchain_llvm_nm" ]; then
        run_embedded_script "$root/tarwin-panic/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    else
        skip_gate "panic subsystem embedded gate: not run on this host (no complete swiftc, ld.lld and llvm-nm toolchain)"
    fi
else
    skip_gate "kernel-composition module embedded gates: not run on this host (nice is not on PATH)"
fi

# The guest presentation encoder and shared-memory transport of the tvgpu
# driver compile as no-allocation Embedded Swift objects for every kernel
# target; the block scheduler and its completion-port binding compile
# against the real IPC, device and block wire modules the same way. Both
# are object-only compile evidence of driver code the booted guest
# integrates, so each gates on all three embedded targets like the
# kernel-profile gates above.
run_embedded_script "$root/drivers/tvgpu/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/tarwin-block/tests/BlockProfile/check.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
# The native LibTessera embedded compile proves the library a native Tarwin
# program links is no-allocation Embedded Swift on every kernel target:
# every module of the library surface is specialised for the native image's
# gate, compiled and linked with the one counter instruction its assembly
# provides. Beside the compiler it needs clang, ld.lld, llvm-nm and
# llvm-objdump for the counter object, and nice for the shared machine;
# a host without them reports the gate as harness absence exactly as the
# LibTessera target probe below does.
libtessera_compile_tools=yes
for tool in clang ld.lld llvm-nm llvm-objdump; do
    if ! llvm_tool "$tool"; then
        libtessera_compile_tools=
    fi
done
if [ -n "$libtessera_compile_tools" ] && have nice; then
    run_embedded_script "$root/libtessera/Tests/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
else
    skip_gate "LibTessera embedded compile: not run on this host (clang, ld.lld, llvm-nm, llvm-objdump or nice is not available)"
fi

# The speculation-index and stack-protector gates inspect the compiled
# security objects with the LLVM binutils: the first reads symbols and
# disassembly through llvm-nm and llvm-objdump on PATH, the second links
# with the ld.lld and reads with the llvm-nm beside the compiler. Both
# resolve through the embedded toolchain shims of run_script_embedded, so a
# host whose toolchain carries no LLVM companions reports the gates as
# machine-local absence instead of failing the kernel property under test.
security_object_tools=yes
for tool in llvm-nm llvm-objdump; do
    if ! llvm_tool "$tool"; then
        security_object_tools=
    fi
done
if [ -n "$security_object_tools" ]; then
    run_embedded_script "$root/tarwin-security/check-speculation-index-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
else
    skip_gate "speculation-index embedded gate: not run on this host (llvm-nm or llvm-objdump is not available)"
fi
if ! select_gate_group "$root/tarwin-security/check-stack-protector-embedded.sh"; then
    :
elif embedded_toolchain && [ -n "$embedded_toolchain_llvm_nm" ]; then
    run_embedded_script "$root/tarwin-security/check-stack-protector-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
else
    skip_gate "stack-protector embedded gate: not run on this host (no complete swiftc, ld.lld and llvm-nm toolchain)"
fi

entry_assembly_tools=yes
for tool in clang llvm-nm llvm-objdump; do
    if ! llvm_tool "$tool"; then
        entry_assembly_tools=
    fi
done
if [ -n "$entry_assembly_tools" ]; then
    run_compile_script "$root/tarwin-arch-aarch64/tests/check-entry-assembly.sh"
    run_compile_script "$root/tarwin-arch-x64/tests/check-entry-assembly.sh"
    run_compile_script "$root/tarwin-arch-rv64/tests/check-entry-assembly.sh"
else
    skip_gate "entry assembly checks: not run on this host (clang, llvm-nm or llvm-objdump is not available)"
fi
run_embedded_script "$root/tarwin-arch-x64/tests/check-embedded.sh" x86_64-unknown-none-elf
run_embedded_script "$root/tarwin-arch-rv64/tests/check-embedded.sh" riscv64-none-none-eabi
# The rv64 probes share one compile-queue shim layer. Prove that boundary
# itself with fake toolchain commands before the probes below depend on it:
# direct compile-pipeline admissions, reuse of the driver's selected tool in
# build children, no nested admission inside an already queued gate and no
# silent unqueued fallback when swiftq is absent. The gate runs no real
# compiler, so it needs neither the embedded toolchain nor a host queue.
run_script "$root/tarwin-arch-rv64/tests/check-compile-queue.sh"
run_embedded_script "$root/tarwin-arch-aarch64/tests/check-embedded-typecheck.sh" aarch64-none-none-elf
run_compile_script "$root/tarwin-arch-aarch64/tests/check-stack-depth.sh"
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/MemoryRoutinesProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/PreemptionProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/IPIProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/ShootdownProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/LPIProbe/run.sh" aarch64-none-none-elf
# The aarch64 wired-interrupt probe is the GIC SPI analogue of the rv64
# probe below: software-injected edge wires and the PL031 level wire boot
# through the production distributor operations and exception entry on QEMU.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/WiredInterruptProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/EntropyProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/FirmwareIdleProbe/run.sh" aarch64-none-none-elf
# The aarch64 and rv64 power-port probes boot the same firmware-idle machine
# shape as the architecture probes beside them, but enter idle through the
# production power ports the kernel composition uses.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-power/power-ports/tests/Aarch64IdleProbe/run.sh" aarch64-none-none-elf
# The aarch64 performance port is the memory-mapped analogue of the rv64
# probe below: mapping admission, every access width, read-merge-write field
# preservation, refusal before partial writes and maximum-before-desired
# write order all execute through the production embedded port on QEMU's
# virt machine, with ordinary RAM standing in for the channel registers the
# machine does not implement.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-power/power-ports/tests/Aarch64PerformanceProbe/run.sh" aarch64-none-none-elf
# The terminal power transitions are boot-chain integration evidence of the
# same machine boundary: PSCI SYSTEM_RESET, and SYSTEM_RESET2 where the
# firmware plane implements it, re-enter the real aarch64 entry object with
# RAM preserved, then SYSTEM_OFF ends the virtual machine. The probe is
# assembly-only, so its execution does not depend on Embedded Swift.
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SystemResetProbe/run.sh"
# The aarch64 hard-lockup watchdog source is the PMUv3 analogue of the x64
# and rv64 counter probes below: discovery, exact programming, overflow
# delivery through the real vector entry, claim restart, priority-band
# delivery and disarm all boot on QEMU's virt machine. The probe is
# assembly-only and reports a processor model without an overflow-capable
# cycle counter through its own NOT RUN boundary.
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/HardLockupProbe/run.sh"
# The SBSA generic watchdog is the aarch64 dispatch watchdog boundary beside
# the PMU hard-lockup source above: exact register ownership by the
# production driver, dispatch refresh rules, first-stage timeout evidence
# and warning-state refusal boot on QEMU's virt machine sbsa-gwdt hardware
# emulation. The probe builds its kernel image in Embedded Swift through the
# package's own compile path.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/GenericWatchdogProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/KernelDebugProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/KernelDebugSMPProbe/run.sh" aarch64-none-none-elf
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/ContextSwitchProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/ControlFlowProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/ExceptionVectorProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/GICInterruptProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/GuestEntryProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/KernelEntryProbe/run.sh"
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/KernelFloatingPointProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/KernelShadowStackProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/LPA2TranslationProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/LiveTranslationProbe/run.sh" aarch64-none-none-elf
# The hardware access-flag probe is the walker half of the translation
# matrix beside the live-translation and LPA2 probes above: it builds the
# same kernel and transition roots through the package's own table writers,
# then proves on QEMU's page-table walker that the translation control
# programs exactly the access-flag contract (HA set, HD clear), that a user
# leaf whose access flag software cleared in memory is re-set by the walker
# itself on the next read or write rather than raising the access-flag
# fault, and that the update is access-driven rather than speculative.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/HardwareAccessProbe/run.sh" aarch64-none-none-elf
# The hardware dirty-state probe completes the walker half of that matrix:
# with the access flag already proven above, the same production translation
# control must program HD beside HA, a clean dirty-tracked leaf must survive
# reads unchanged, and the first write must publish the exact dirty DBM
# encoding through QEMU's walker before software consumes and re-arms it.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/HardwareDirtyProbe/run.sh" aarch64-none-none-elf
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/MTEProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SMEStateProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SMEFirstUseProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SVEStateProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SVEFirstUseProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SecondaryEntryProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SpeculationEntryProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/ProcessorAdmissionProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/TLBIRangeProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/UserCopyProbe/run.sh"
# The user guarded-control-stack probe is assembly-only like the user-copy
# boundary beside it: it boots the real vector entry and exception return,
# installs a nonzero initial continuation pointer at EL0 and proves capture,
# dispatcher rewrite, restore and recapture through exact architected
# witnesses rather than a mocked frame.
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/UserGuardedControlProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/UserFaultProbe/run.sh"
# The process counter grant is the aarch64 user-mode half of the architected
# timer boundary: a closed CNTVCT_EL0 traps at EL0 through the real vector
# entry, the exact CNTHCTL_EL2 grant admits the virtual counter and frequency
# without opening the physical counter, and CNTVOFF_EL2 evidence proves the
# fixed host regime keeps the process counter on the host time base. The
# probe is assembly-only like the user-copy and guarded-control probes above.
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/UserCounterProbe/run.sh"
# The retired-instruction meter is the architecture-private measurement half
# beside the user counter grant above: discovery below the watchdog
# reservation, exact kernel-only event programming, user-mode exclusion and
# the stopped-counter guarantee execute on QEMU's precise icount machine.
# It is assembly-only, so it uses the assembly-probe path rather than
# requiring an Embedded Swift capability it never consumes.
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/InstructionMeterProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SyscallEntryProbe/run.sh"
run_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/SVECallBoundaryProbe/run.sh"
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/InstructionCacheProbe/run.sh" aarch64-none-none-elf
# The cache-maintenance probe is the data-cache half beside instruction-cache
# publication above: production range validation and the exact clean, flush
# and whole-line invalidate operations execute over cacheable translated
# memory on QEMU's virt machine.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-arch-aarch64/tests/CacheMaintenanceProbe/run.sh" aarch64-none-none-elf
run_script "$root/tarwin-arch-rv64/tests/check-stack-depth.sh"
run_script "$root/tarwin-arch-x64/tests/check-stack-depth.sh"
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/MemoryRoutinesProbe/run.sh" riscv64-none-none-eabi
# The rv64 cache-block zero probe executes the production Zicboz span loop
# on a hart with the extension enabled: three complete blocks are zeroed
# exactly and nonzero guard blocks prove the loop neither rounds outside nor
# partially owns its span.
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/CacheZeroProbe/run.sh"
# The rv64 instruction-cache probe completes the cache-maintenance matrix:
# local FENCE.I replacement of instructions already fetched plus targeted
# and broadcast SBI RFENCE publication boot on QEMU/OpenSBI through the
# production primitives.
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/InstructionCacheProbe/run.sh"
# The rv64 Zicbom cache-block maintenance probe is the data-cache half
# beside instruction-cache publication above: clean, flush and deterministic
# clean-then-invalidate spans execute over exact architectural memory on a
# hart with the extension enabled, and a QEMU without Zicbom reports the
# probe's own NOT RUN boundary rather than failing.
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/CacheMaintenanceProbe/run.sh"
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/ContextSwitchProbe/run.sh" riscv64-none-none-eabi
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/ControlFlowProbe/run.sh"
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/GuestEntryProbe/run.sh"
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/LiveTranslationProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/PreemptionProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/IPIProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/WiredInterruptProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/ShootdownProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/MemoryRoutinesProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/GuestEntryProbe/run.sh"
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/LiveTranslationProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/PreemptionProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/IPIProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/KernelDebugProbe/run.sh"
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/KernelDebugSMPProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/KernelDebugProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/KernelDebugSMPProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/ShootdownProbe/run.sh" x86_64-unknown-none-elf
# The x64 wired-interrupt probe completes the wired-interrupt matrix beside
# aarch64 and rv64 above: the IOAPIC select/data programming routes COM1's
# IRQ4 wire to an IDT vector, delivery is taken through the production frame
# path and the mask, unmask and edge evidence boot on QEMU's q35 machine.
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/WiredInterruptProbe/run.sh" x86_64-unknown-none-elf
# The remapped-interrupt probe boots the same production x64 entry path with
# VT-d interrupt remapping enabled: the IRTA/GCMD/GSTS cold start publishes a
# remappable IOAPIC route, COM1's edge reaches the IRTE vector and x2APIC
# destination, and the mask edge evidence executes on QEMU's q35 machine.
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/RemappedInterruptProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/MachineCheckProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/ContextSwitchProbe/run.sh"
# The exact-vector context switch probe beside the portable context-switch
# probe above: the complete-eager-vector x64 switch executes under a
# processor model with AVX-512F and every AVX-512 XSAVE component, and a
# model without them reports the probe's own bounded absence marker rather
# than failing.
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/VectorContextProbe/run.sh"
# The APX context probe is the extended-register half of the exact context
# switch beside the vector probe above: R16...R31 state survives every
# complete extended switch through architectural standard-format XSAVE
# images, a first-entered thread sees the architectural all-zero initial
# state and the process-boundary extended form executes where IBPB is
# enumerated. A processor model without APX_F and XSAVE component 19
# reports the probe's own bounded absence marker rather than failing. The
# probe is assembly-only.
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/APXContextProbe/run.sh"
# The lazy AMX state probe is the tile-state half of the exact x64 context
# matrix beside the vector and APX probes above: ring-3 first use traps
# through the architectural XFD mechanism and the real mask-exact XSAVE and
# XRSTOR objects preserve a populated tile exactly. A processor model without
# AMX tile state, both XSAVE components and XFD reports the probe's own
# bounded absence marker rather than failing. The probe is assembly-only.
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/AMXLazyStateProbe/run.sh"
# The x64 hard-lockup performance-counter source boots beside its rv64
# analogue below: the production counter choice and MSR programming re-arm
# each whole period through the local-APIC performance entry, and a
# processor model without a usable counter or x2APIC reports NOT RUN
# through the probe's own boundary rather than failing.
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/HardLockupProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/ExceptionVectorProbe/run.sh"
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/KernelEntryProbe/run.sh"
# FRED is the architectural x64 event-entry path beside the legacy interrupt
# gates above: boot the production entry object, deliver a ring-3 system call
# through it and verify the ERETU user round trip. A simulator without FRED
# reports the probe as missing harness evidence through the script's own
# unsupported boundary.
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/FredEntryProbe/run.sh"
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/UserCopyProbe/run.sh"
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/UserFaultProbe/run.sh"
# User control-flow state is the x64 user-mode half of the control-flow
# enforcement boundary: the real syscall-entry and IRET user-return objects
# activate supervisor CET, publish IA32_U_CET/IA32_PL3_SSP for a user thread
# and save and restore that state across ring-3 system calls. A processor
# model without supervisor shadow stacks and IBT reports the probe's own
# bounded absence marker rather than failing. The probe is assembly-only.
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/UserControlFlowProbe/run.sh"
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/SyscallEntryProbe/run.sh"
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/APTrampolineProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/ExceptionVectorProbe/run.sh"
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/KernelEntryProbe/run.sh"
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/UserCopyProbe/run.sh"
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/UserModeEntryProbe/run.sh"
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/UserFaultProbe/run.sh"
# The rv64 system-call entry probe completes the user-boundary matrix beside
# aarch64 and x64: four real ecalls capture their integer evidence file,
# composition answers return through frame a0...a3 and floating-point and
# vector state survive every crossing. A QEMU without Zicfilp and Zicfiss
# reports the probe's own NOT RUN boundary.
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/SyscallEntryProbe/run.sh"
# The rv64 timer-counter probe is the counter-grant and Sstc half of the
# user boundary beside the system-call entry probe above: user rdtime
# admission and revocation through scounteren, exact stimecmp state and
# supervisor timer delivery, retirement and masking all execute through the
# real user-entry and trap paths. A QEMU without Sstc, Zicfilp and Zicfiss
# reports the probe's own NOT RUN boundary.
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/TimerCounterProbe/run.sh"
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/ControlFlowProbe/run.sh"
# Supervisor protection keys are the x64 supervisor-memory isolation half
# beside the user-copy and control-flow probes: one keyed supervisor leaf,
# IA32_PKRS write/access-disable enforcement and the gated writer's exact
# key-opening preservation all execute through the real exception-entry and
# frame-return objects. A processor model without PKS reports the probe's
# own bounded absence marker rather than failing.
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/SupervisorProtectionKeysProbe/run.sh"
# User protection keys are the user-memory half beside the supervisor-key
# probe above: exact PKRU context preservation, keyed leaf read/write and
# access-disable faults, WRPKRU reopening and execution refusal all boot
# through the real x64 user-entry, exception-return and machine-context
# objects.
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/UserProtectionKeysProbe/run.sh"
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/FiveLevelPagingProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/HardwareEntropyProbe/run.sh"
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/IdleWaitProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-power/power-ports/tests/HaltIdleProbe/run.sh" x86_64-unknown-none-elf
# The MWAIT idle-port probe is the MONITOR/MWAIT half of the x64 idle ports
# beside the HLT probe above: admission and refusal, a wake sent before the
# wait and timer-ended waits through the production X64IdlePort boot on
# QEMU's emulation, and on a host CPU with MONITOR under hardware
# virtualization the held-pending interrupt delivery runs for real.
run_embedded_probe qemu-system-x86_64 "$root/tarwin-power/power-ports/tests/MwaitIdleProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/KernelFloatingPointProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/MonitorWaitProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/ProcessorIdentityProbe/run.sh"
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/ProcessorAdmissionProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/SpeculationEntryProbe/run.sh"
# The x64 ACPI system-reset probe completes the terminal-power matrix beside
# the aarch64 PSCI probe above and the rv64 SBI probe below: checksum-valid
# RSDP, root-table and FADT discovery, wrong-space refusal, scalar-image
# inspection and the validated terminal system-I/O port write all execute on
# QEMU's q35 machine. An accepted reset never returns, so the probe's pass
# marker immediately before the write plus QEMU's clean -no-reboot exit is
# the positive machine evidence; absent firmware reset-register evidence is
# the probe's own bounded NOT RUN boundary. It compiles through its own
# queue-aware pipeline, so the embedded probe wrapper supplies only the host
# equipment and Embedded Swift capability verdicts.
run_embedded_probe qemu-system-x86_64 "$root/tarwin-arch-x64/tests/SystemResetProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/EntropyProbe/run.sh"
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/FirmwareIdleProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-riscv64 "$root/tarwin-power/power-ports/tests/Rv64IdleProbe/run.sh" riscv64-none-none-eabi
# The rv64 performance port boots against machine-mode firmware implementing
# SBI CPPC: register-width probing, maximum-before-desired writes, width and
# firmware refusals, and the surviving target request all execute through the
# production power-port code at the firmware boundary.
run_embedded_probe qemu-system-riscv64 "$root/tarwin-power/power-ports/tests/Rv64PerformanceProbe/run.sh" riscv64-none-none-eabi
# The rv64 system-reset probe is the terminal power counterpart of the
# aarch64 PSCI probe above: SRST discovery and the production terminal ECALL
# sequence end QEMU/OpenSBI after the pass marker, so the machine boundary
# itself is the evidence.
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/SystemResetProbe/run.sh"
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/KernelFloatingPointProbe/run.sh" riscv64-none-none-eabi
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/MachineIdentityProbe/run.sh"
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/ProcessorAdmissionProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/HardLockupProbe/run.sh" riscv64-none-none-eabi
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/SpeculationEntryProbe/run.sh"

# Memory-management, security, syscall, panic, probe-toolchain, counter and
# hypervisor execution probes: the remaining portable probes of the tree,
# each booting its composed kernel under the ISA's emulator.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-mm/ports/tests/LargeRangeProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-riscv64 "$root/tarwin-mm/ports/tests/LargeRangeProbeRv64/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-x86_64 "$root/tarwin-mm/ports/tests/LargeRangeProbeX64/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-mm/ports/tests/TaggedHeapProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-mm/ports/tests/UserTranslationsProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-riscv64 "$root/tarwin-mm/ports/tests/UserTranslationsProbeRv64/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-x86_64 "$root/tarwin-mm/ports/tests/UserTranslationsProbeX64/run.sh" x86_64-unknown-none-elf
run_embedded_multiarch_probe "$root/tarwin-security/tests/SecurityExecutionProbe/run.sh"
run_embedded_probe qemu-system-x86_64 "$root/tarwin-security/tests/SpeculationExecutionProbe/run.sh" x86_64-unknown-none-elf
run_embedded_multiarch_probe "$root/tarwin-syscall/tests/UserTrapProbe/run.sh"
libtessera_probe_tools=yes
for tool in swiftc clang ld.lld llvm-objcopy; do
    if ! llvm_tool "$tool"; then
        libtessera_probe_tools=
    fi
done
if [ -n "$libtessera_probe_tools" ]; then
    # The native LibTessera target probe boots an unprivileged process on
    # each available ISA and drives typed library calls through the kernel's
    # real trap decoder, dispatcher and call providers.
    run_embedded_multiarch_probe "$root/libtessera/Tests/TargetProbe/run.sh"
else
    skip_gate "LibTessera target probe: not run on this host (swiftc, clang, ld.lld or llvm-objcopy is not available)"
fi
run_embedded_multiarch_probe "$root/tarwin-probe/tests/NativeHitProbe/run.sh"
run_embedded_multiarch_probe "$root/tarwin-panic/tests/LivePanicProbe/run.sh"

# The live recovery probe boots the production recovery program itself: bare
# on the aarch64 and rv64 machines and as the x64 machine's firmware, then
# drives the real serial recovery wire with tarwin-recover and verifies the
# device state from the emulator's memory. It is boot evidence beside the
# panic probe above and the section 6 recovery-chain matrix below, never
# host-only wire evidence.
if ! select_gate_group "$root/tarwin-panic/recovery/LiveRecoveryProbe/run.sh"; then
    :
elif [ -z "$guest_archs" ] || ! have timeout || ! have nice; then
    skip_gate "live recovery probe: not run on this host (no QEMU system emulator, timeout or nice is on PATH)"
else
    # The architecture list is a deliberate word split: one argument per ISA.
    # shellcheck disable=SC2086
    select_embedded_archs $guest_archs
    if [ -n "$embedded_missing_archs" ]; then
        skip_gate "live recovery probe: not run for $embedded_missing_archs on this host (swiftc cannot compile that ISA's Embedded Swift target)"
    fi
    if [ -z "$embedded_selected_archs" ]; then
        skip_gate "live recovery probe: not run on this host (swiftc cannot compile Embedded Swift for any available ISA)"
    elif embedded_toolchain; then
        recovery_probe_archs=
        recovery_probe_objcopy_missing=
        for recovery_arch in $embedded_selected_archs; do
            if [ "$recovery_arch" = x64 ] && [ -z "$embedded_toolchain_llvm_objcopy" ]; then
                recovery_probe_objcopy_missing=yes
            else
                recovery_probe_archs="$recovery_probe_archs $recovery_arch"
            fi
        done
        recovery_probe_archs=${recovery_probe_archs# }
        if [ -n "$recovery_probe_objcopy_missing" ]; then
            skip_gate "live recovery probe: not run for x64 on this host (llvm-objcopy is not available)"
        fi
        if [ -n "$recovery_probe_archs" ]; then
            mkdir -p "$out/recovery-probe-build"
            # The architecture list is a deliberate word split: one argument per ISA.
            # shellcheck disable=SC2086
            ( export RECOVERY_PROBE_SCRATCH="$out/recovery-probe-build"
              run_script_embedded "$root/tarwin-panic/recovery/LiveRecoveryProbe/run.sh" $recovery_probe_archs )
        fi
    else
        skip_gate "live recovery probe: not run on this host (no complete swift, swiftc, clang and ld.lld toolchain)"
    fi
fi

# The recovery boot set probe is the boot-chain integration of recovery
# itself: a signed BOOT-RECOVERY set whose kernel is the recovery program is
# verified, measured and entered by tarboot's real SoC payload on QEMU's
# virt machines under section 6.6, after the same kernel booted as slot A's
# serves nobody, and the recovery wire is then driven over the machine's
# serial port through status, diagnostics, repair, restore, erase, reinstall
# and restart, with the device state read out of the emulator's memory
# rather than trusted from the tool's output. It runs one machine per ISA
# (aarch64 or rv64), so beside the emulators it needs swtpm, python3, an
# OpenSSL that signs ML-DSA-65, the Embedded Swift toolchain tarboot builds
# with and for rv64 a QEMU new enough that its SBI firmware offers landing
# pads and shadow stacks (10.x and later ship one; TARBOOT_SBI naming a
# firmware image overrides that requirement). All of it is machine-local
# harness equipment: absence is reported, never failed.
recovery_set_tools=yes
for tool in swtpm python3 timeout nice; do
    if ! have "$tool"; then
        recovery_set_tools=
    fi
done
recovery_set_openssl=$(command -v "${OPENSSL:-openssl}" 2>/dev/null || true)
if [ -z "$recovery_set_openssl" ] || ! "$recovery_set_openssl" list -signature-algorithms 2>/dev/null | grep -q ML-DSA-65; then
    recovery_set_tools=
fi
if ! select_gate_group "$root/tarwin-panic/recovery/RecoveryBootSet/run.sh"; then
    :
elif [ -z "$recovery_set_tools" ]; then
    skip_gate "recovery boot set probe: not run on this host (swtpm, python3, timeout, nice or an ML-DSA-65 OpenSSL is not on PATH)"
else
    recovery_set_archs=
    recovery_set_missing=
    for recovery_set_arch in aarch64 rv64; do
        case " $guest_archs " in
            *" $recovery_set_arch "*) ;;
            *) continue ;;
        esac
        case $recovery_set_arch in
            aarch64) recovery_set_target=aarch64-none-none-elf ;;
            rv64) recovery_set_target=riscv64-none-none-eabi ;;
        esac
        if ! embedded_swift_capable "$recovery_set_target"; then
            recovery_set_missing="$recovery_set_missing $recovery_set_arch(embedded)"
            continue
        fi
        if [ "$recovery_set_arch" = rv64 ] && [ -z "${TARBOOT_SBI:-}" ]; then
            recovery_set_qemu_major=$(qemu-system-riscv64 --version 2>/dev/null | sed -n 's/^QEMU emulator version \([0-9][0-9]*\)\..*/\1/p' | head -n 1)
            case ${recovery_set_qemu_major:-0} in
                ''|*[!0-9]*) recovery_set_qemu_major=0 ;;
            esac
            if [ "$recovery_set_qemu_major" -lt 10 ]; then
                recovery_set_missing="$recovery_set_missing rv64(sbi)"
                continue
            fi
        fi
        recovery_set_archs="$recovery_set_archs $recovery_set_arch"
    done
    recovery_set_archs=${recovery_set_archs# }
    recovery_set_missing=${recovery_set_missing# }
    if [ -n "$recovery_set_missing" ]; then
        skip_gate "recovery boot set probe: not run for $recovery_set_missing on this host (swiftc cannot compile that ISA's Embedded Swift target, or the rv64 firmware is too old for landing pads and shadow stacks)"
    fi
    if [ -z "$recovery_set_archs" ]; then
        skip_gate "recovery boot set probe: not run on this host (no QEMU system emulator for aarch64 or rv64)"
    elif embedded_toolchain; then
        for recovery_set_arch in $recovery_set_archs; do
            mkdir -p "$out/recovery-set-build-$recovery_set_arch"
            ( export RECOVERY_PROBE_SCRATCH="$out/recovery-set-build-$recovery_set_arch"
              run_script_embedded "$root/tarwin-panic/recovery/RecoveryBootSet/run.sh" "$recovery_set_arch" )
        done
    else
        skip_gate "recovery boot set probe: not run on this host (no complete swift, swiftc, clang and ld.lld toolchain)"
    fi
fi
run_embedded_probe qemu-system-aarch64 "$root/tarwin-trace/counters/tests/Aarch64CounterProbe/run.sh" aarch64-none-none-elf
# The rv64 counter probe is the SBI half of the same section 28.3 boundary:
# the machine firmware configures and delegates the hart counters while the
# production supervisor access proves counting, filtering, sampling and the
# stopped-counter contract on QEMU's virt machine.
run_embedded_probe qemu-system-riscv64 "$root/tarwin-trace/counters/tests/Rv64CounterProbe/run.sh" riscv64-none-none-eabi
# The x64 counter probe completes the section 28.3 counter matrix beside
# aarch64 and rv64: architectural PMU cycle and instruction counts, privilege
# filtering, overflow sampling and the stopped-counter guarantee boot on
# QEMU's q35 machine. Its emulator-feature boundary is inside the probe: a
# QEMU whose CPU model cannot publish architectural performance monitoring
# prints `x64 counters: NOT RUN` and exits zero, which the common probe
# accounting above records as missing harness evidence rather than a passed
# counter verdict. The probe's own build pipeline already queues its compiler
# and linker invocations.
run_embedded_probe qemu-system-x86_64 "$root/tarwin-trace/counters/tests/X64CounterProbe/run.sh" x86_64-unknown-none-elf
run_probe qemu-system-aarch64 "$root/tarwin-hv/tests/ArmStageTwoProbe/run.sh"
run_probe qemu-system-riscv64 "$root/tarwin-hv/tests/RVStageTwoProbe/run.sh"
# The rv64 G-stage invalidation probe boots the production HFENCE.GVMA
# primitive itself: a cached nonidentity guest-physical translation observes
# the replacement backing after both the per-VMID and all-VMID fence forms.
run_probe qemu-system-riscv64 "$root/tarwin-arch-rv64/tests/StageTwoInvalidationProbe/run.sh"
run_probe qemu-system-x86_64 "$root/tarwin-hv/tests/X64StageTwoProbe/run.sh"

# The full stage-two guest-entry matrix boots the monitor in its probe and
# kernel profiles on all three ISAs and its interrupt profiles on aarch64 and
# rv64, then executes the Intel VMX/EPT diagnostic under Bochs. Unlike the
# portable probes above, the matrix names every ISA unconditionally and its
# Bochs half needs the emulator's BIOS and VGA ROM images. Reproduce those
# machine-local harness requirements here: absence is reported, never a
# failed hypervisor verdict.
stage_two_entry_tools=yes
for tool in qemu-system-aarch64 qemu-system-x86_64 qemu-system-riscv64 nice bochs; do
    if ! have "$tool"; then
        stage_two_entry_tools=
    fi
done
bochs_share=${BOCHS_SHARE:-}
if [ -z "$bochs_share" ] && have brew; then
    bochs_prefix=$(brew --prefix bochs 2>/dev/null || true)
    if [ -n "$bochs_prefix" ]; then
        bochs_share=$bochs_prefix/share/bochs
    fi
fi
if [ -z "$bochs_share" ] ||
    [ ! -f "$bochs_share/BIOS-bochs-latest" ] ||
    [ ! -f "$bochs_share/VGABIOS-lgpl-latest.bin" ]; then
    stage_two_entry_tools=
fi
if ! select_gate_group "$root/conformance/check-guest-entry.sh"; then
    :
elif [ -z "$stage_two_entry_tools" ]; then
    skip_gate "stage-two guest-entry matrix: not run on this host (all three QEMU system emulators, nice, bochs or the Bochs BIOS/VGA ROM images are not available)"
else
    select_embedded_archs aarch64 x64 rv64
    if [ -n "$embedded_missing_archs" ]; then
        skip_gate "stage-two guest-entry matrix: not run on this host (swiftc cannot compile Embedded Swift for $embedded_missing_archs)"
    elif embedded_toolchain && [ -n "$embedded_toolchain_llvm_nm" ] && [ -n "$embedded_toolchain_llvm_objcopy" ]; then
        run_script_embedded "$root/conformance/check-guest-entry.sh"
    else
        skip_gate "stage-two guest-entry matrix: not run on this host (no complete swift, swiftc, clang, ld.lld, llvm-nm and llvm-objcopy toolchain)"
    fi
fi
run_embedded_multiarch_probe "$root/tarwin-update/tests/SoftRebootProbe/run.sh"

run_embedded_multiarch_probe "$root/tarwin-loader/tests/LoaderExecutionProbe/run.sh"
run_embedded_probe qemu-system-aarch64 "$root/tarwin-sched/tests/Aarch64SchedulingProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-sched/tests/Aarch64SMPSchedulingProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-sched/tests/X64SchedulingProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-sched/tests/X64SMPSchedulingProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-riscv64 "$root/tarwin-sched/tests/Rv64SchedulingProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-riscv64 "$root/tarwin-sched/tests/Rv64SMPSchedulingProbe/run.sh" riscv64-none-none-eabi

# NativeDriverKit and LibTesseraTarwin must carry the macOS 26 floor of
# the Tarwin packages they compile against. While either manifest lags,
# their dependent host suites cannot compile on macOS; that Apple
# deployment-floor conflict does not exist on the other hosts this gate
# runs on. Detect the manifests instead of hard-coding the exclusion: the
# suites enter automatically as soon as the dependency floor is fixed.
native_driverkit_host_ready=yes
if [ "$(uname -s)" = Darwin ]; then
    native_driverkit_host_ready=
    native_driverkit_floors=yes
    for native_driverkit_manifest in \
        "$root/../devicekit/Package.swift" \
        "$root/../libtessera/app/Backend/Tarwin/Package.swift"
    do
        if [ ! -f "$native_driverkit_manifest" ] ||
            ! grep -Eq 'macOS\((\.v26|"26(\.0)?")\)' "$native_driverkit_manifest"; then
            native_driverkit_floors=
        fi
    done
    native_driverkit_host_ready=$native_driverkit_floors
fi

native_driverkit_suite_blocked() {
    case $1 in
        ../devicekit|drivers/rtc|drivers/usb|tarwin-gpu/kmetal-driver/tarwin-address|tarwin-gpu/kmetal-driver/tarwin-fence)
            [ -z "$native_driverkit_host_ready" ]
            ;;
        *) return 1 ;;
    esac
}

if have_swiftq; then
    # The hosted architecture is host-only support rather than a kernel
    # package; the kernel sweep below runs each kernel package exactly once.
    run_swift_gate swift test --package-path "$root/tarwin-arch-hosted" \
        --scratch-path "$out/host-tarwin-arch-hosted"
    # The loader split suites are portable host boot-chain integration rather
    # than macOS-only evidence: they resolve image closures, place their
    # memory and verify the W0 root and install chain on every host the
    # platform gate runs on.
    run_swift_gate swift test --package-path "$root/tarwin-loader/linking" \
        --scratch-path "$out/host-boot-loader-linking"
    run_swift_gate swift test --package-path "$root/tarwin-loader/loader-memory" \
        --scratch-path "$out/host-boot-loader-memory"
    run_swift_gate swift test --package-path "$root/tarwin-loader/w0" \
        --scratch-path "$out/host-boot-w0"
    run_swift_gate swift test --package-path "$root/../tessera/build/tarwin" --scratch-path "$out/host-bootstrap"

    # Boot-composition host suites: the kernel composition's own firmware
    # package walks the static ACPI tables of x64's section 6.7 processor
    # enumeration and section 30.1 reset exactly as the linked kernel
    # compiles it, and the stage-0 packager's suite proves the W0 image and
    # boot-set production the signed boot chains below boot. Neither the
    # composition builds nor the QEMU boots substitute for these packages'
    # own host evidence; like the bootstrap suite above they are portable
    # host integration of the boot chain rather than macOS-only paths.
    run_swift_gate swift test --package-path "$root/../tessera/build/tarwin-kernel/firmware" \
        --scratch-path "$out/host-kernel-firmware" --filter TarwinKernelFirmwareTests
    run_swift_gate swift test --package-path "$root/../tessera/build/tarwin-stage0" \
        --scratch-path "$out/host-stage0" --filter Stage0ImageTests
    # The kernel-profile preflight checker is the compile-gate integration
    # the composition builds are admitted under: its suite proves the
    # checker accepts exactly kernel/tessera modules with nounwind native
    # bodies, non-empty instructions and the feature-free base bodies of
    # assembly variant sets, refusing wrong profiles, platforms, module
    # names and degenerate bodies. Portable host evidence of the boot
    # chain's compiler contract beside the firmware and stage-0 suites,
    # not macOS-only evidence; the package's single small test target is
    # the whole suite, so it runs unfiltered.
    run_swift_gate swift test --package-path "$root/../tessera/build/tarwin-profile" \
        --scratch-path "$out/host-tarwin-profile"

    # Release packaging validation: the independent check release automation runs
    # before a publication directory is served, the reproducible train package
    # archive format and the release metadata contract. Host artifact evidence
    # beside the composition builds above; its benchmark is the operation-level
    # performance signal of the validation pass.
    run_swift_gate swift test --package-path "$root/packaging" --scratch-path "$out/host-packaging"

    # Boot-update host integration: the conformance boot target composes the
    # kernel handoff and tarboot admission rules on the host, the end-to-end
    # evidence target proves the boundary evaluator every QEMU boot below is
    # scored by, and the update and recovery targets drive train authority,
    # soft-reboot placement, slot restoration, system-volume recovery and the
    # recovery host cable through their production implementations. These are
    # filtered host integration targets, not the section 6 QEMU boots they
    # prepare and score.
    run_swift_gate swift test --package-path "$root/conformance" \
        --scratch-path "$out/host-conformance-boot" --filter BootConformanceTests
    run_swift_gate swift test --package-path "$root/conformance/e2e" \
        --scratch-path "$out/host-boot-chain-evidence" --filter BootChainEvidenceTests
    run_swift_gate swift test --package-path "$root/tarwin-update" \
        --scratch-path "$out/host-boot-update" --filter TarwinUpdateTests
    run_swift_gate swift test --package-path "$root/tarwin-panic/recovery" \
        --scratch-path "$out/host-panic-recovery" --filter TarwinPanicRecoveryTests

    # NativeDriverKit is the user-mode driver boundary underneath the native
    # driver integrations below: its suite exercises device access and DMA
    # domain behaviour through the real LibTesseraTarwin call surface rather
    # than only as a dependency of the rtc, usb and KMetal suites. It stands
    # behind the same deployment-floor probe: while either foreign manifest
    # still declares a pre-macOS-26 floor the suite cannot compile on macOS,
    # and it enters automatically once that root cause is fixed.
    if ! swift_suite_selected "$root/../devicekit"; then
        :
    elif native_driverkit_suite_blocked ../devicekit; then
        skip_gate "NativeDriverKit host suite: not run on this macOS host (NativeDriverKit or LibTesseraTarwin still declares a pre-macOS-26 floor)"
    else
        run_swift_gate swift test --package-path "$root/../devicekit" \
            --scratch-path "$out/host-native-driverkit" --filter NativeDriverKitTests
    fi

    # Driver unit integration: every driver package's host suite exercises its
    # production logic — queue geometry, wire formats, validation and state
    # machines — against simulated device surfaces. These are portable host
    # component tests of the same driver binaries the QEMU boots and the
    # device-restart guest evidence above load; guest boot evidence never
    # substitutes for each driver's own unit evidence. The virtio and tvgpu
    # paravirtual drivers stand in this portable loop as well: tvgpu's
    # MosaicMetal cases are behind canImport(Metal), so non-macOS hosts still
    # exercise its portable guest-driver integration while macOS additionally
    # reads back through the real queue. drivers/rtc and drivers/usb depend
    # on NativeDriverKit; the deployment-floor probe above admits them on
    # macOS once its manifests are raised, while other hosts exercise them
    # now because the Apple floor is not part of their build there.
    for driver_package in \
        drivers/acpi-ec \
        drivers/acpi-power \
        drivers/acpi-thermal \
        drivers/adreno-gpu \
        drivers/gpio \
        drivers/hid-sensors \
        drivers/i2c-designware \
        drivers/i2c-hid \
        drivers/input \
        drivers/nvme \
        drivers/pinctrl \
        drivers/platform \
        drivers/ps2 \
        drivers/rtc \
        drivers/scmi \
        drivers/tvgpu \
        drivers/ufs \
        drivers/usb \
        drivers/usb-audio \
        drivers/usb-bluetooth \
        drivers/usb-ccid \
        drivers/usb-dfu \
        drivers/usb-net \
        drivers/usb-printer \
        drivers/usb-serial \
        drivers/usb-storage \
        drivers/usb-typec \
        drivers/usb-video \
        drivers/usb4 \
        drivers/virtio
    do
        if ! swift_suite_selected "$root/$driver_package"; then
            continue
        fi
        if native_driverkit_suite_blocked "$driver_package"; then
            skip_gate "$driver_package host suite: not run on this macOS host (NativeDriverKit or LibTesseraTarwin still declares a pre-macOS-26 floor)"
            continue
        fi
        driver_scratch=$(echo "$driver_package" | tr / -)
        run_swift_gate swift test --package-path "$root/$driver_package" \
            --scratch-path "$out/host-driver-$driver_scratch"
    done

    # Kernel package unit integration: every kernel primitive, platform and
    # file-system package's own host suite exercises its production objects,
    # IPC, memory, scheduling, time, synchronization, security, syscall,
    # loader, device, GPU, block, network, probe, power, panic, trace and
    # TRFS logic against host-constructed surfaces. The conformance suites
    # below drive these packages through whole-kernel scenarios and the QEMU
    # boots boot them; neither substitutes for each package's own unit
    # evidence, exactly as with the drivers above. tarwin-power/thermal
    # stands with them: its parity reference is the host-built LibTesseraNative
    # decoder, not the NativeDriverKit graph of the exclusions above.
    for kernel_package in \
        kcore \
        tarboot \
        tarwin-arch-aarch64 \
        tarwin-arch-rv64 \
        tarwin-arch-x64 \
        tarwin-block \
        tarwin-block/kernel-ports \
        tarwin-block/qos \
        tarwin-block/qos/kernel \
        tarwin-block/qos/lifecycle-consumer \
        tarwin-boot \
        tarwin-device \
        tarwin-device/device-memory \
        tarwin-device/kernel \
        tarwin-device/restart \
        tarwin-device/restart-paths \
        tarwin-gpu \
        tarwin-gpu/gpu-donation \
        tarwin-gpu/gpu-kernel \
        tarwin-gpu/gpu-memory \
        tarwin-gpu/memory \
        tarwin-hv \
        tarwin-ipc \
        tarwin-ipc/kernel \
        tarwin-ipc/ring-memory \
        tarwin-ipc/services \
        tarwin-loader \
        tarwin-mm \
        tarwin-mm/calls \
        tarwin-mm/memory-kernel \
        tarwin-mm/ports \
        tarwin-net \
        tarwin-object \
        tarwin-object/revoke \
        tarwin-panic \
        tarwin-panic/faults \
        tarwin-panic/record \
        tarwin-power \
        tarwin-power/kernel-log \
        tarwin-power/kernel-net-wake \
        tarwin-power/log \
        tarwin-power/power-kernel \
        tarwin-power/power-ports \
        tarwin-power/thermal \
        tarwin-probe \
        tarwin-probe/probe-kernel \
        tarwin-sched \
        tarwin-sched/ports \
        tarwin-sched/sched-kernel \
        tarwin-security \
        tarwin-security/attest \
        tarwin-security/ports \
        tarwin-security/security-kernel \
        tarwin-sync \
        tarwin-sync/advanced \
        tarwin-syscall \
        tarwin-syscall/arch-copy \
        tarwin-syscall/diagnostics \
        tarwin-syscall/launch \
        tarwin-syscall/providers \
        tarwin-syscall/streams \
        tarwin-syscall/work-intervals \
        tarwin-time \
        tarwin-time/deep \
        tarwin-trace \
        tarwin-trace/counters \
        tarwin-trace/counters/session-kernel \
        trfs \
        trfs/journal \
        trfs/kernel
    do
        kernel_scratch=$(echo "$kernel_package" | tr / -)
        run_swift_gate swift test --package-path "$root/$kernel_package" \
            --scratch-path "$out/host-kernel-$kernel_scratch"
    done

    # Kernel sub-package, user-mode driver and VMM unit integration: the
    # split packages of the kernel primitives (IPC large messages, memory
    # reclamation and virtualization, IPv6 and TCP, probe compilation and
    # verification, scheduler energy, randomness, syscall channel, edge and
    # wait-donation paths, trace debug-image and Perfetto export), the KMetal
    # driver contract, plus the reference VMM and its device models all carry
    # portable host suites over their production implementations. The
    # aggregate package tests above do not reach these targets: their own
    # suites are the host component evidence for the paths the boots
    # exercise. The kmetal-driver address and fence packages stand behind
    # the same NativeDriverKit deployment-floor probe as drivers/rtc above.
    # The TRFS external reference stands below the loop rather than in it:
    # its suite skips every reference comparison unless TRFS_XREF_PYTHON
    # names a Python carrying the pinned cryptography package, so a plain
    # swift test of the package is no evidence of the external references
    # at all.
    for unit_package in \
        tarwin-gpu/kmetal-driver \
        tarwin-gpu/kmetal-driver/tarwin-address \
        tarwin-gpu/kmetal-driver/tarwin-fence \
        tarwin-ipc/large \
        tarwin-mm/reclaim \
        tarwin-mm/virt \
        tarwin-net/ipv6 \
        tarwin-net/tcp \
        tarwin-probe/compiler \
        tarwin-probe/verified \
        tarwin-sched/energy \
        tarwin-security/random \
        tarwin-syscall/channel-calls \
        tarwin-syscall/edge \
        tarwin-syscall/wait-donation \
        tarwin-trace/debug-image \
        tarwin-trace/export \
        tvmm \
        tvmm/devices
    do
        if ! swift_suite_selected "$root/$unit_package"; then
            continue
        fi
        if native_driverkit_suite_blocked "$unit_package"; then
            skip_gate "$unit_package host suite: not run on this macOS host (NativeDriverKit or LibTesseraTarwin still declares a pre-macOS-26 floor)"
            continue
        fi
        unit_scratch=$(echo "$unit_package" | tr / -)
        run_swift_gate swift test --package-path "$root/$unit_package" \
            --scratch-path "$out/host-unit-$unit_scratch"
    done

    # The TRFS external-reference conformance run: the XTS half of the
    # format is checked against the NIST CAVP vectors and the pinned
    # pyca/cryptography reference, and the dependency-free second writer is
    # read back by the production implementation. The package's own run.sh
    # assembles all of it, but only when its Python carries the pinned
    # cryptography package; that installation is machine-local harness
    # preparation needing python3's venv and the package index, so it is
    # probed here once and absence is reported rather than failed. The pin
    # itself is read out of run.sh so the probe cannot drift from the
    # reference it prepares. run.sh invokes `swift test` literally, so a
    # shim routes that compile through the machine-wide queue exactly as
    # the direct invocations above do.
    if ! select_gate_group "$root/trfs/external-reference/run.sh"; then
        :
    elif have python3 && have swift; then
        xref_pin=$(sed -n "s/.*pip.*-q install '\(cryptography[^']*\)'.*/\1/p" \
            "$root/trfs/external-reference/run.sh" | head -n 1)
        xref_venv=$out/xref-venv
        xref_ready=
        if [ -n "$xref_pin" ] && python3 -m venv "$xref_venv" >/dev/null 2>&1 &&
            "$xref_venv/bin/pip" -q install "$xref_pin" >/dev/null 2>&1; then
            xref_ready=yes
        fi
        if [ -n "$xref_ready" ]; then
            xref_shim=$out/xref-swift-shim
            write_swift_queue_shim "$xref_shim"
            ( export TRFS_XREF_VENV="$xref_venv" PATH="$xref_shim:$PATH"
              run_script "$root/trfs/external-reference/run.sh" )
        else
            skip_gate "TRFS external-reference conformance: not run on this host (python3 cannot prepare the pinned cryptography reference of run.sh)"
        fi
    else
        skip_gate "TRFS external-reference conformance: not run on this host (python3 or swift is not on PATH)"
    fi

    # Hardware-validated Linux guest integration: the reference VMM boots a
    # real Linux kernel through the host's KVM, exercises the KVM call gate
    # and, where nested VMX is available, boots the same guest on Tarwin's
    # own Intel run path. This is the hardware user-mode virtualization half
    # beside the portable tvmm host suites above. The runner invokes
    # `swift test` literally, so the same temporary command shim routes that
    # compile and test through the machine-wide queue. Linux distribution
    # kernels are often readable only by root, so mirror the runner's kernel
    # discovery here and report missing harness evidence rather than turning
    # an unreadable host boot image into a VMM failure.
    kvm_guest_deselected=
    if ! select_gate_group "$root/tvmm/tests/linux-guest/run-kvm-tests.sh"; then
        kvm_guest_deselected=yes
    fi
    kvm_guest_ready=
    if [ -z "$kvm_guest_deselected" ] && [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] &&
        [ -r /dev/kvm ] && [ -w /dev/kvm ] && have swift && have nice; then
        kvm_guest_ready=yes
    fi
    if [ -n "$kvm_guest_ready" ]; then
        if [ -n "${TVMM_LINUX_INITRD:-}" ]; then
            if [ ! -r "$TVMM_LINUX_INITRD" ]; then
                kvm_guest_ready=
            fi
        else
            for kvm_guest_tool in busybox cpio gzip; do
                if ! have "$kvm_guest_tool"; then
                    kvm_guest_ready=
                fi
            done
        fi
    fi
    kvm_guest_kernel=
    if [ -n "$kvm_guest_ready" ]; then
        if [ -n "${TVMM_LINUX_KERNEL:-}" ]; then
            if [ -r "$TVMM_LINUX_KERNEL" ]; then
                kvm_guest_kernel=yes
            fi
        else
            for kvm_guest_candidate in "/boot/vmlinuz-$(uname -r)" /boot/vmlinuz; do
                if [ -r "$kvm_guest_candidate" ]; then
                    kvm_guest_kernel=yes
                    break
                fi
                if [ -f "$kvm_guest_candidate" ] && have sudo && sudo -n true 2>/dev/null; then
                    kvm_guest_kernel=yes
                    break
                fi
            done
        fi
    fi
    if [ -n "$kvm_guest_deselected" ]; then
        :
    elif [ -n "$kvm_guest_ready" ] && [ -n "$kvm_guest_kernel" ]; then
        kvm_guest_shim=$out/kvm-guest-swift-shim
        write_swift_queue_shim "$kvm_guest_shim"
        kvm_guest_work=${TVMM_KVM_WORK:-$out/tvmm-kvm-tests}
        ( export TVMM_KVM_WORK="$kvm_guest_work" PATH="$kvm_guest_shim:$PATH"
          run_script "$root/tvmm/tests/linux-guest/run-kvm-tests.sh" )
    else
        skip_gate "hardware-validated Linux guest integration: not run on this host (requires Linux x86-64 with a writable /dev/kvm, a readable or TVMM_LINUX_KERNEL-named guest kernel, swift and nice, plus busybox, cpio and gzip unless TVMM_LINUX_INITRD is set)"
    fi
else
    skip_gate "host SwiftPM and release packaging integration: not run on this host (the swiftq compile queue is not available)"
fi

# Conformance guest scripts boot one machine for every ISA this host's
# emulators cover. Missing harness tools are machine-local absence, never a
# failed kernel assertion.
run_guest_script() {
    script=$1
    if ! gate_selected "$script"; then
        note_gate_deselected "$script"
        return 0
    fi
    if [ -z "$guest_archs" ] || ! have timeout || ! have nice; then
        skip_gate "$script: not run on this host (no QEMU system emulator, timeout or nice is on PATH)"
        return 0
    fi
    # The architecture list is a deliberate word split: one argument per ISA.
    # shellcheck disable=SC2086
    select_embedded_archs $guest_archs
    guest_embedded_archs=$embedded_selected_archs
    guest_embedded_missing=$embedded_missing_archs
    if [ -n "$guest_embedded_missing" ]; then
        guest_embedded_missing=" $guest_embedded_missing"
    fi
    if [ -z "$guest_embedded_archs" ]; then
        skip_gate "$script: not run on this host (swiftc cannot compile Embedded Swift for any available ISA)"
        return 0
    fi
    if [ -n "$guest_embedded_missing" ]; then
        skip_gate "$script: not run for$guest_embedded_missing on this host (swiftc cannot compile that ISA's Embedded Swift target)"
    fi
    ( export TARWIN_GUEST_ARCHS="$guest_embedded_archs"; run_script_embedded "$script" )
}

# Boot TarwinBoot's measured slot-selection and fallback behavior in the
# three-ISA conformance guest. This is a real boot of the guest image under
# QEMU; it is not a claim that a production kernel image boots yet.
run_guest_script "$root/conformance/check-boot-guest.sh"

# Core kernel conformance execution: the Objects/IPC and finite Scheduling and
# Time cases boot on the guest machines and drive the production kernel
# packages on their virtual CPUs. Their serial captures are scored by the
# conformance adapter's transcript parser and the controller's own checkers.
# This is QEMU development evidence beside the freestanding probes above, not
# signed production-boot or physical-reference acceptance evidence. The
# machine-clock preemption bound remains its own diagnostic because it needs
# QEMU's instruction-counting configuration.
run_guest_script "$root/conformance/check-objects-ipc-guest.sh"
run_guest_script "$root/conformance/check-scheduling-guest.sh"

# The remaining pure-boot conformance guest plans: the same machine shape and
# scoring path as the Objects/IPC and Scheduling boots above, so they gate
# here with them. The §32 limit cases measure each boundary alone and under
# concurrent use on every processor; the Allocator cases drive the kernel's
# small-object arena; the Memory cases drive the memory-object space,
# compressor, swap ledger, pressure policy and shared-virtual-addressing
# table; the Probes cases enter verified probes through the kernel's
# dispatcher, helper entries and real maps; the Power cases run the kernel's
# suspend path through thousands of real idle-state entries and wakes on each
# machine's own processors, wake timer, alarm device and interrupt
# controller. The System calls suite enters every call of the generated table
# through the kernel's dispatcher; calls no provider of the image serves are
# reported not-composed by design, so its captures are scored against the
# recorded syscall boundary instead of a pass verdict, and a regression, a
# misbehaving composed call or an out-of-date record fails the gate.
run_guest_script "$root/conformance/check-limits-guest.sh"
run_guest_script "$root/conformance/check-allocator-guest.sh"
run_guest_script "$root/conformance/check-memory-guest.sh"
run_guest_script "$root/conformance/check-probes-guest.sh"
run_guest_script "$root/conformance/check-power-guest.sh"
run_guest_script "$root/conformance/check-syscalls-guest.sh"

# The remaining pure-boot conformance guest plans of the same machine shape:
# the Security cases (capability-only admission, CPU admission, speculation
# CPU model and key isolation), the Trace cases (ring filtering, counter
# ownership, per-CPU and user events, monotonicity and counter callchains),
# the Network suite's packetdrill case driving the kernel's Embedded Swift
# TCP transport segment for segment, the Loader and code-signing cases, and
# the Storage suite's TRFS crash-consistency, encryption and I/O QoS cases.
# Each boots the conformance guest on every ISA this host's emulators cover
# and is scored by the same adapter and controller checkers as the gates
# above.
run_guest_script "$root/conformance/check-security-guest.sh"
run_guest_script "$root/conformance/check-trace-guest.sh"
run_guest_script "$root/conformance/check-network-guest.sh"
run_guest_script "$root/conformance/check-loader-guest.sh"

# The read-only storage guest is the monitor-harness disk boot beneath the
# adapter-scored Storage suite: on each ISA it enters the debug guest through
# the real stage-two monitor and verifies both an intact TRFS page and the
# rejection of a tampered payload. The script names all three ISAs
# unconditionally, so it gates on the host covering every emulator and
# embedded target. Its harness polls a bounded serial capture, so it needs
# nice but not the timeout command the conformance guest plans use.
if ! select_gate_group "$root/conformance/check-storage-guest.sh"; then
    :
elif have qemu-system-aarch64 && have qemu-system-x86_64 && have qemu-system-riscv64 && have nice; then
    if embedded_toolchain; then
        select_embedded_archs aarch64 x64 rv64
        if [ -z "$embedded_missing_archs" ]; then
            run_script_embedded "$root/conformance/check-storage-guest.sh"
        else
            skip_gate "storage guest: not run on this host (swiftc cannot compile Embedded Swift for $embedded_missing_archs)"
        fi
    else
        skip_gate "storage guest: not run on this host (no complete swift, swiftc, clang and ld.lld toolchain)"
    fi
else
    skip_gate "storage guest: not run on this host (not all three QEMU system emulators or nice are on PATH)"
fi
run_guest_script "$root/conformance/check-storage-suite-guest.sh"

# TRFS storage integration beneath the adapter-scored suite. The profile
# gates compile the volume's measured mount, key derivation, AES-XTS sector
# path and block channel for every kernel target without a heap; they are
# compile-time kernel evidence of the same family as the kernel-profile
# gates above, so each gates on the embedded targets it compiles. GuestIO is
# the host protocol regression of the debug-guest storage wire: it compiles
# and runs on the host Swift toolchain alone, so it gates wherever the other
# host evidence does.
run_embedded_script "$root/trfs/tests/EarlyRootProfile/check.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/trfs/tests/KeysProfile/check.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/trfs/tests/XtsProfile/check.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
run_embedded_script "$root/trfs/tests/BlockVolumeProfile/check.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
# The crash-consistency journal substrate and the TRFSKernel module that
# joins TRFS to the kernel compile as freestanding Embedded Swift with heap
# allocation disabled for every kernel target, the kernel-side modules they
# join compiled the same way beneath them. Both are object-only evidence of
# the same family as the profile gates above; every compile inside them
# runs under nice on the shared machine, so the pair gates on nice once,
# exactly as the kernel-composition module gates do.
if have nice; then
    run_embedded_script "$root/trfs/journal/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
    run_embedded_script "$root/trfs/kernel/check-embedded.sh" aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi
else
    skip_gate "TRFS journal and kernel embedded gates: not run on this host (nice is not on PATH)"
fi
run_compile_script "$root/trfs/tests/GuestIO/check.sh"

# The TRFS guest boots are boot integration evidence beside the read-only
# storage guest above: each compiles TRFS, the kernel keyring, the block
# channel and a virtio-blk driver for every kernel target, links a
# freestanding guest image per ISA and boots it under QEMU — the block guest
# through three writable mounts of one encrypted disk that is searched for
# plaintext after each boot, the CPU-cipher guest comparing the instruction
# cipher with the portable one on a memory disk. Both name all three ISAs
# and every compiler companion unconditionally, and a missing emulator fails
# the check itself, so the gate here is the whole harness: every emulator,
# timeout, every embedded target and the complete swiftc, clang, ld.lld and
# llvm-nm toolchain the scripts resolve as the compiler's siblings.
if ! select_gate_group "$root/trfs/tests/BlockGuest/check.sh" "$root/trfs/tests/CpuAesGuest/check.sh"; then
    :
elif have qemu-system-aarch64 && have qemu-system-x86_64 && have qemu-system-riscv64 && have timeout; then
    select_embedded_archs aarch64 x64 rv64
    if [ -n "$embedded_missing_archs" ]; then
        skip_gate "TRFS guest boots: not run on this host (swiftc cannot compile Embedded Swift for $embedded_missing_archs)"
    elif embedded_toolchain && [ -n "$embedded_toolchain_llvm_nm" ]; then
        run_script_embedded "$root/trfs/tests/BlockGuest/check.sh"
        # The CPU-cipher guest enters its rv64 machine with zkne and zknd on,
        # which QEMU's rv64 CPU model carries from 7.0 on; an older emulator
        # fails the check itself, so the gate reproduces its requirement.
        qemu_rv64_major=$(qemu-system-riscv64 --version 2>/dev/null | sed -n 's/^QEMU emulator version \([0-9][0-9]*\)\..*/\1/p' | head -n 1)
        case $qemu_rv64_major in
            ''|*[!0-9]*) qemu_rv64_major=0 ;;
        esac
        if [ "$qemu_rv64_major" -ge 7 ]; then
            run_script_embedded "$root/trfs/tests/CpuAesGuest/check.sh"
        else
            skip_gate "TRFS CPU-cipher guest: not run on this host (qemu-system-riscv64 7.0 or later is required for Zkne and Zknd)"
        fi
    else
        skip_gate "TRFS guest boots: not run on this host (no complete swift, swiftc, clang, ld.lld and llvm-nm toolchain)"
    fi
else
    skip_gate "TRFS guest boots: not run on this host (not all three QEMU system emulators or timeout are on PATH)"
fi

# The machine-clock preemption bound is its own diagnostic because it needs
# QEMU's instruction-counting configuration, which the script itself sets
# up; icount is machine-independent, so it gates wherever QEMU does.
run_guest_script "$root/conformance/check-preemption-guest.sh"

# The GPU guest plan: memory charging, the device-local aperture, fences,
# address spaces, user-mode queues, presentation deadline, the KMetal driver
# contract on the paravirtual GPU and the device interface, then the
# doorbell-revocation case nested beneath the image on each ISA. Every
# processor feature it needs (the hypervisor extension, SVM with nested
# paging) is configured on the emulated machine itself, so nothing here is
# machine-local beyond QEMU. The doorbell phases name all three ISAs
# unconditionally, so the plan gates on the host covering every one.
if ! select_gate_group "$root/conformance/check-gpu-guest.sh"; then
    :
elif have qemu-system-aarch64 && have qemu-system-x86_64 && have qemu-system-riscv64 && have timeout && have nice; then
    # The architecture list is a deliberate word split: one argument per ISA.
    # shellcheck disable=SC2086
    select_embedded_archs $guest_archs
    if [ -z "$embedded_missing_archs" ]; then
        ( export TARWIN_GUEST_ARCHS="$guest_archs"; run_script_embedded "$root/conformance/check-gpu-guest.sh" )
    else
        skip_gate "gpu guest: not run on this host (swiftc cannot compile Embedded Swift for $embedded_missing_archs)"
    fi
else
    skip_gate "gpu guest: not run on this host (not all three QEMU system emulators, timeout or nice are on PATH)"
fi

# The Devices cases need an aarch64 machine whose SMMUv3 has the global
# bypass register, which QEMU models from 8.0 on. Each script exits 2 when
# the emulator is too old or absent, so the gate here is the host's QEMU
# version: a host without one new enough reports the plans rather than
# failing them, exactly as a missing emulator does.
qemu_aarch64_major=
if have qemu-system-aarch64; then
    qemu_aarch64_major=$(qemu-system-aarch64 --version 2>/dev/null | sed -n 's/^QEMU emulator version \([0-9][0-9]*\)\..*/\1/p' | head -n 1)
fi
case $qemu_aarch64_major in
    ''|*[!0-9]*) qemu_aarch64_major=0 ;;
esac
if ! select_gate_group "$root/conformance/check-devices-guest.sh" "$root/conformance/check-device-restart-guest.sh" "$root/conformance/check-device-hotplug-guest.sh"; then
    :
elif [ "$qemu_aarch64_major" -ge 8 ] && have timeout && have nice && embedded_swift_capable aarch64-none-none-elf; then
    run_script_embedded "$root/conformance/check-devices-guest.sh"
    run_script_embedded "$root/conformance/check-device-restart-guest.sh"
    run_script_embedded "$root/conformance/check-device-hotplug-guest.sh"
else
    skip_gate "devices, device restart and device hot-plug guests: not run on this host (no qemu-system-aarch64 8.0 or later, timeout, nice or embedded aarch64 Swift)"
fi

# The debug-dump guest writes a kernel memory dump through QEMU's NVMe,
# virtio-blk and UFS controllers and the host verifies every dumped byte
# against the disk images. QEMU models UFS from 8.2 on, so the plan runs on
# the subset of this host's emulated ISAs whose QEMU has the device; a host
# with none reports it rather than failing it.
if ! select_gate_group "$root/conformance/check-dump-guest.sh"; then
    :
else
    dump_archs=""
    for dump_arch in $guest_archs; do
        case $dump_arch in
            aarch64) dump_qemu=qemu-system-aarch64 ;;
            x64) dump_qemu=qemu-system-x86_64 ;;
            rv64) dump_qemu=qemu-system-riscv64 ;;
            *) continue ;;
        esac
        if "$dump_qemu" -device help 2>&1 | grep -q '^name "ufs-lu"'; then
            dump_archs="$dump_archs $dump_arch"
        fi
    done
    dump_archs=${dump_archs# }
    if [ -n "$dump_archs" ]; then
        # The architecture list is a deliberate word split: one argument per ISA.
        # shellcheck disable=SC2086
        select_embedded_archs $dump_archs
        dump_archs=$embedded_selected_archs
        if [ -n "$embedded_missing_archs" ]; then
            skip_gate "dump guest: not run for $embedded_missing_archs on this host (swiftc cannot compile that ISA's Embedded Swift target)"
        fi
    fi
    if [ -n "$dump_archs" ] && have timeout && have nice; then
        ( export TARWIN_GUEST_ARCHS="$dump_archs"; run_script_embedded "$root/conformance/check-dump-guest.sh" )
    else
        skip_gate "dump guest: not run on this host (no QEMU with a UFS device and embedded Swift target, timeout or nice)"
    fi
fi

# The section 34.2 round-trip comparator measures the host Linux kernel's
# pipe, Unix-socket and futex ping-pong: the reference half of the IPC
# round-trip budgets the Tarwin workload of tarwin-ipc is scored against.
# The comparator measures Linux only, so on any other host its own exit 77
# reports it as not run here; on a Linux host without the C compiler it
# builds with, the host is missing harness evidence rather than a failed
# measurement.
if [ "$(uname -s)" = Linux ] && ! have "${CC:-cc}"; then
    skip_gate "ipc round-trip comparator: not run on this host (no C compiler)"
else
    ipc_round_trip_work=$out/ipc-round-trip
    mkdir "$ipc_round_trip_work"
    run_script "$root/tarwin-ipc/linux/run.sh" "$ipc_round_trip_work"
fi

# Boot-chain integration: run the whole section 6 validation matrix on one
# tree snapshot. Composition is host artifact evidence for every accepted
# architecture; the boot-chain, boot-configuration admission, firmware
# handoff, slot, soft-reboot, recovery and CPU bring-up rows boot or drive
# machines under QEMU. A boot that stops anywhere but its recorded boundary
# fails here; a chain the tree cannot yet build or boot is the ledger's
# recorded implementation boundary, not a regression. Composition and the
# boot-chain boundary remain hard gates on every machine the host can run.
# The deeper rows also need machine-local firmware, a TPM emulator and image
# tools, so the matrix report is what distinguishes their missing harness
# evidence from a contradiction of the boot contract.
if ! select_gate_group "$root/boot-tests.sh"; then
    :
elif [ -n "$guest_archs" ]; then
    select_embedded_archs aarch64 x64 rv64
    boot_embedded_archs=$embedded_selected_archs
    if [ -n "$embedded_missing_archs" ]; then
        skip_gate "boot-tests.sh: not run for $embedded_missing_archs on this host (swiftc cannot compile that ISA's Embedded Swift target)"
    fi
    boot_work=$out/boot-tests
    mkdir "$boot_work"
    boot_status=0
    if [ -n "$boot_embedded_archs" ]; then
        # The matrix's exit status carries more than pass/fail — 2 is
        # missing machine-local harness evidence rather than a boot
        # contradiction — so this invocation reads the real status itself
        # and records the distinction below instead of the automatic
        # recording in run_script. The architecture list is a deliberate
        # word split: one argument per ISA.
        # shellcheck disable=SC2086
        ( export TARWIN_BOOT_TESTS_WORK="$boot_work"; tarwin_gate_no_record=yes
          run_script_embedded "$root/boot-tests.sh" $boot_embedded_archs ) || boot_status=$?
    else
        skip_gate "boot-tests.sh: not run on this host (swiftc cannot compile Embedded Swift for any boot architecture)"
    fi
    boot_report=$boot_work/section6-validation.tsv
    core_rows=0
    core_no_verdict=0
    expected_core_no_verdict=0
    extended_no_verdict=0
    if [ -f "$boot_report" ]; then
        boot_summary=$(awk -F '\t' -v available=" $guest_archs " '
            $1 ~ /^#/ { next }
            NF >= 4 {
                if ($1 == "composition") {
                    core_rows += 1
                    if ($4 == "no-verdict") core_no_verdict += 1
                } else if ($1 == "boot-chain") {
                    core_rows += 1
                    if ($4 == "no-verdict") {
                        if (index(available, " " $3 " ") > 0) core_no_verdict += 1
                        else expected_core_no_verdict += 1
                    }
                } else if ($4 == "no-verdict") {
                    extended_no_verdict += 1
                }
            }
            END {
                print core_rows + 0, core_no_verdict + 0,
                    expected_core_no_verdict + 0, extended_no_verdict + 0
            }
        ' "$boot_report")
        # The summary is four numeric fields, deliberately word split here.
        # shellcheck disable=SC2086
        set -- $boot_summary
        core_rows=$1
        core_no_verdict=$2
        expected_core_no_verdict=$3
        extended_no_verdict=$4
    fi
    case $boot_status in
        0) ;;
        2)
            missing=$((expected_core_no_verdict + extended_no_verdict))
            if [ "$core_rows" -eq 0 ] || [ "$core_no_verdict" -ne 0 ] || [ "$missing" -eq 0 ]; then
                echo "boot-tests.sh: composition or an available boot chain produced no verdict" >&2
                note_gate_failure "$root/boot-tests.sh (composition or an available boot chain produced no verdict)"
            else
                skip_gate "boot-tests.sh: $missing section 6 row(s) not run on this host (missing emulator, firmware or boot harness tools)"
            fi
            ;;
        *) note_gate_failure "$root/boot-tests.sh" ;;
    esac
else
    skip_gate "boot-tests.sh boot matrix: not run on this host (no QEMU system emulator is on PATH)"
    select_embedded_archs aarch64 x64 rv64
    if [ -n "$embedded_missing_archs" ]; then
        skip_gate "boot-tests.sh composition: not run for $embedded_missing_archs on this host (swiftc cannot compile that ISA's Embedded Swift target)"
    fi
    if [ -n "$embedded_selected_archs" ]; then
        # The architecture list is a deliberate word split: one argument per ISA.
        # shellcheck disable=SC2086
        run_script_embedded "$root/boot-tests.sh" --only=composition $embedded_selected_archs
    else
        skip_gate "boot-tests.sh composition: not run on this host (swiftc cannot compile Embedded Swift for any boot architecture)"
    fi
fi

# The hosted composition and sandboxed task preflight are macOS integration
# paths. They boot Tarwind in user mode, exercise its syscall gate and start
# the real tarwin-task executable; they are not native-boot evidence.
if [ "$(uname -s)" = Darwin ] && ! have_swiftq; then
    skip_gate "hosted user-mode Tarwin and macOS integration: not run on this host (the swiftq compile queue is not available)"
elif [ "$(uname -s)" = Darwin ]; then
    run_swift_gate swift test --package-path "$root/conformance/tarwind-hosted" \
        --scratch-path "$out/host-tarwind-hosted" --filter HostedConformanceTests
    # The sibling tarwin-hosted package is the production user-mode kernel,
    # not a conformance composition: its target boots Tarwind and drives the
    # launch, pager, memory, object, IPC, scheduling, storage, network,
    # signing and diagnostics paths through the hosted machine and real
    # providers. Run it beside the composition checks so this root gate
    # exercises the user-mode kernel itself rather than only its wiring.
    run_swift_gate swift test --package-path "$root/../tessera/build/tarwin-hosted" \
        --scratch-path "$out/hosted-tarwind-kernel" --filter TarwindKernelTests
    run_script "$root/conformance/hosted-e2e/check.sh"
    # User-mode client integration: LibTessera's native surface runs every
    # domain against the production kernel providers and wire transport rather
    # than a mock client boundary, the namespace package adds the Node, File
    # and Watch calls over a mounted TRFS volume, and tarwin-task exercises the
    # real macOS task executable, transport and check-in example beside the
    # lifecycle composition that joins task standing to memory pressure and
    # teardown. These are host user-mode integration points of the same kernel
    # the hosted preflight boots; the executable's macOS-only transport tests
    # belong inside this Darwin gate.
    run_swift_gate swift test --package-path "$root/libtessera" \
        --scratch-path "$out/hosted-libtessera"
    run_swift_gate swift test --package-path "$root/libtessera/namespace-tests" \
        --scratch-path "$out/hosted-libtessera-namespace"
    # The native backend underneath LibTessera is a user-mode integration
    # boundary of its own: the word transport and call tables, object,
    # event and wait calls, port-ring waiting and polling, random fast paths
    # and provider validation all have direct suites beside the domain-level
    # integration above. TarwinHostedImage is the macOS launch boundary those
    # clients enter through: it rewrites verified syscall and TLS traps in a
    # task image and binds each enrolled trap to the process, thread and
    # veneer the hosted kernel gate later decodes. Dependency builds of these
    # packages never run their tests, so wire the direct suites here.
    run_swift_gate swift test --package-path "$root/../libtessera/app/Backend/Tarwin" \
        --scratch-path "$out/hosted-libtessera-tarwin-backend" --filter NativeEntryTests
    run_swift_gate swift test --package-path "$root/../libtessera/app/Backend/Tarwin/ring-backend" \
        --scratch-path "$out/hosted-libtessera-ring-backend" --filter NativeRingTests
    run_swift_gate swift test --package-path "$root/../libtessera/app/Backend/Tarwin/random-backend" \
        --scratch-path "$out/hosted-libtessera-random-backend" --filter NativeRandomTests
    run_swift_gate swift test --package-path "$root/../libtessera/app/Backend/Tarwin/hosted/TarwinHostedImage" \
        --scratch-path "$out/hosted-tarwin-hosted-image" --filter TarwinHostedImageTests
    run_swift_gate swift test --package-path "$root/tarwin-task" \
        --scratch-path "$out/hosted-tarwin-task"
    run_swift_gate swift test --package-path "$root/tarwin-task/lifecycle" \
        --scratch-path "$out/hosted-tarwin-task-lifecycle"
    # Hosted user-mode package integration: exercise the production hosted
    # machine, secure-element root, pager, loader, syscall gate, scheduler,
    # clock, security, counter, block, network, file-system, observation and
    # nested-virtualization paths on the real host kernel. These are the
    # hosted integration points of the boot and platform composition; the
    # aggregate conformance runner below is not a substitute for their own
    # integration tests. HostedPanic
    # and SecureElement live under tests because they are their packages'
    # hosted integration probes rather than product packages.
    for hosted_package in \
        tarboot/tests/SecureElement:secure-element \
        tarwin-block/hosted/tarwin-block-hosted:block \
        tarwin-hv/nested:hv-nested \
        tarwin-loader/hosted/TarwinLoaderHosted:loader \
        tarwin-loader/hosted/TarwinLoaderProtected:loader-protected \
        tarwin-loader/hosted/integration:loader-integration \
        tarwin-mm/hosted/TarwinMMHosted:mm \
        tarwin-mm/hosted/Integration:mm-integration \
        tarwin-net/hosted/tarwin-net-hosted:net \
        tarwin-panic/tests/HostedPanic:panic \
        tarwin-power/hosted-clocks:power-clocks \
        tarwin-power/net-wake:power-net-wake \
        tarwin-sched/hosted:sched \
        tarwin-security/hosted:security \
        tarwin-sync/hosted:sync \
        tarwin-syscall/hosted:syscall-gate \
        tarwin-syscall/hosted/kernel-gate:kernel-gate \
        tarwin-syscall/hosted/trap-decode:trap-decode \
        tarwin-time/hosted:time \
        tarwin-trace/counters/hosted:counters \
        tarwin-trace/observe:observe \
        trfs/hosted/trfs-hosted:trfs
    do
        package=${hosted_package%%:*}
        scratch=${hosted_package#*:}
        run_swift_gate swift test --package-path "$root/$package" \
            --scratch-path "$out/hosted-package-$scratch"
    done
    # Hosted driver and kernel-subpackage conformance coverage is already
    # inside the portable host loops above: on this macOS host those loops
    # execute the same `swift test --package-path` invocations with the same
    # arguments. Repeating them here would double the largest part of the
    # Darwin gate without adding evidence, so the hosted gate carries only
    # the integration entry points that do not already run portably.
    # Boot image and handoff integration: the tarwin-image suites link, sign,
    # compose, stage and verify complete kernel images and boot sets through
    # the production tarboot admission paths, and the bootopts suites draw
    # staged placements and validate whole boot-information handoffs against
    # the train's completeness rules. These are the host integration points
    # of the boot chain the section 6 matrix boots; both packages build only
    # for macOS hosts, so they stand inside the Darwin gate beside the
    # user-mode composition rather than in the cross-platform host loop.
    run_swift_gate swift test --package-path "$root/tarwin-image" \
        --scratch-path "$out/host-boot-image"
    run_swift_gate swift test --package-path "$root/tarwin-image/bootopts" \
        --scratch-path "$out/host-bootopts"
    # macOS platform integration: the host device wire, capture and driver
    # packages and the Metal-backed display and GPU paths run against this
    # Mac's real IOKit, HID, audio, power and Metal services. Their evidence
    # is host integration evidence beside the user-mode kernel boots, not
    # evidence of the production drivers running inside a booted Tarwin.
    for macos_package in \
        drivers/metal-gpu:metal-gpu \
        drivers/mac-audio:audio \
        drivers/mac-display:display \
        drivers/mac-hid:hid \
        drivers/mac-power:power
    do
        package=${macos_package%%:*}
        scratch=${macos_package#*:}
        run_swift_gate swift test --package-path "$root/$package" \
            --scratch-path "$out/hosted-macos-$scratch"
    done
    # Hosted user-mode conformance execution: the kernel conformance suites of
    # section 34.1 run natively, every case booting its own
    # TarwinArchHostedMachine and driving the kernel packages' production code
    # on the machine's virtual CPUs through the port conformances of
    # kernel-ports. The evidence envelope names the tarwin-hosted system, so
    # it is development evidence beside the QEMU boots above, never native
    # acceptance. kernel-ports carries the machine's own port conformances
    # (boot, devices, scheduling, security, syscall, time and trace); the
    # conformance package's runner boots one machine per case and its suite
    # execution tests score the kernel behavior those boots observe.
    run_swift_gate swift test --package-path "$root/tarwin-arch-hosted/kernel-ports" \
        --scratch-path "$out/host-kernel-ports"
    run_swift_gate swift test --package-path "$root/tarwin-arch-hosted/conformance" \
        --scratch-path "$out/hosted-conformance"
    # The hosted kernel conformance drivers are the execution half of that
    # composition: rather than scoring the runner's own behavior, they build
    # the tarwin-hosted-conformance product and boot one fresh production
    # TarwinArchHostedMachine per case, validating the driver-owned evidence
    # envelope of every boot. The bounded core population carries the
    # cross-suite smoke cases — object lifetime, IPC rings, syscall dispatch
    # origins, scheduling, copy-on-write memory, loader integrity, security
    # admission, boot fallback and the exact CPU limit. The extended
    # population beside it covers the implemented acceptance-catalog device,
    # power, probe, exact-limit and trace cases whose million-entry and broad
    # device evidence is deliberately too expensive for the core report;
    # leaving it unwired would make that implemented registry untested dead
    # code. Both are the same hosted development evidence the suite above
    # carries, never native acceptance. The scripts queue their own
    # dependency-graph build through the compile queue and reuse SwiftPM's
    # package build directory, so they run unwrapped here exactly like the
    # hosted-e2e preflight. Each takes one mandatory empty work directory its
    # evidence remains in, exactly as the host-suite runner hands it one; the
    # harness keeps that scratch inside its own output tree and removes it
    # after the run because the verdict rows, not the per-case captures, are
    # the gate's evidence. Their missing-equipment exits are usage
    # and host-check failures rather than the probes' 77, so the nice check
    # is lifted here exactly as for the Metal host validation below.
    if have nice; then
        hosted_core_work="$out/hosted-kernel-core-work"
        hosted_extended_work="$out/hosted-kernel-extended-work"
        mkdir -p "$hosted_core_work" "$hosted_extended_work"
        run_script "$root/conformance/check-hosted-kernel-conformance.sh" "$hosted_core_work"
        run_script "$root/conformance/check-hosted-kernel-extended-conformance.sh" "$hosted_extended_work"
        rm -rf "$hosted_core_work" "$hosted_extended_work"
    else
        skip_gate "hosted kernel conformance drivers: not run on this host (nice is not on PATH)"
    fi
    # Malformed-input and massive-scale host conformance. The fuzz harnesses
    # feed valid, tampered and arbitrary bytes to the kernel's input surfaces
    # (image loading and paging, syscall entry and dispatch, network
    # reassembly and filters, storage, boot handoff, update trains,
    # firmware, HID and input rings, virtio, USB, NVMe, TVMM, GPU, power and
    # the object, IPC and sync primitives) and score acceptance and refusal
    # against the specification. The scale suite sustains the section 32
    # populations live at once: hundreds of thousands of handles, messages,
    # timers, completion operations, threads, mappings and connections,
    # through the production kernel primitives on the host, the evidence
    # that the boundaries the limits suite admits stay correct at full
    # population. Both are host component evidence over the same production
    # packages the guests boot, never on-target acceptance.
    run_swift_gate swift test --package-path "$root/conformance/fuzz" \
        --scratch-path "$out/host-fuzz"
    run_swift_gate swift test --package-path "$root/conformance/scale" \
        --scratch-path "$out/host-scale"
    # Hosted Metal presentation validation: the guest-driver presentation
    # encoder, TVMM and MosaicMetal run against this Mac's actual Metal queue
    # with every pixel read back. The hosted pass is also the bounded
    # failure-recovery and adversarial-input evidence the booted guest relay
    # does not drive. Hosted development evidence, not a booted guest or
    # physical scanout.
    if have nice; then
        run_script "$root/conformance/check-metal-host.sh"
    else
        skip_gate "hosted Metal presentation validation: not run on this host (nice is not on PATH)"
    fi
else
    skip_gate "hosted user-mode Tarwin integration requires macOS; not run on $(uname -s)"
fi

# The W1 embedded composition builds through SwiftPM's --toolchain layout,
# which no shim directory can stand in for: it genuinely requires the
# operator-named swift.org toolchain in EMBEDDED_SWIFTC. That requirement is
# machine-local harness equipment, so its absence is recorded like every
# other missing equipment in this gate — a host without the variable carried
# no record of the composition rows at all, and a selection naming only them
# read as a vacuous mistyping rather than missing equipment. The selection is
# decided before the equipment probe exactly as the composite probe groups
# below decide theirs, so a selection reaching only these rows is never
# mistaken for a mistyped selector on a host that cannot execute them.
if ! select_gate_group "W1 embedded composition (aarch64-none-none-elf)" \
    "W1 embedded composition (x86_64-unknown-none-elf)" \
    "W1 embedded composition (riscv64-none-none-eabi)"; then
    :
elif [ -n "${EMBEDDED_SWIFTC:-}" ] && have_swiftq; then
    composition="$root/../tessera/build/tarwin"
    bin=$(CDPATH= cd -- "$(dirname -- "$EMBEDDED_SWIFTC")" && pwd)
    for target in aarch64-none-none-elf x86_64-unknown-none-elf riscv64-none-none-eabi; do
        dest="$out/$target"
        mkdir "$dest"
        # Resolve the W1 dependency graph in regular Embedded mode. Some
        # higher-level device registries allocate; the checked roots below cannot.
        set -- --package-path "$composition" --scratch-path "$dest/build" \
            --triple "$target" --toolchain "$bin/.." -c release
        if ! gate_selected "W1 embedded composition ($target)"; then
            note_gate_deselected "W1 embedded composition ($target)"
            continue
        fi
        record_gate_line gate-executed "W1 embedded composition ($target)"
        if run_swiftq "$bin/swift" build "$@" --target TarwinW1Bootstrap -Xswiftc -wmo \
            -Xswiftc -enable-experimental-feature -Xswiftc Embedded \
            -Xswiftc -enable-experimental-feature -Xswiftc Extern \
            -Xswiftc -enable-experimental-feature -Xswiftc Volatile; then
            modules=$(run_swiftq "$bin/swift" build "$@" --show-bin-path)/Modules
            for src in "$root/kcore/Sources/KCore" "$root/tarwin-boot/Sources/TarwinBoot" \
                "$root/tarboot/Sources/Tarboot" "$root/tarwin-arch-aarch64/Sources/TarwinArchAarch64" \
                "$root/tarwin-arch-x64/Sources/TarwinArchX64" "$root/tarwin-arch-rv64/Sources/TarwinArchRv64" \
                "$root/tarwin-mm/Sources/TarwinMM" "$root/tarwin-time/Sources/TarwinTime" \
                "$root/tarwin-sched/Sources/TarwinSched" "$root/tarwin-loader/Sources/TarwinLoader" \
                "$composition"/Sources/*; do
                module=$(basename "$src")
                if ! run_swiftq "$bin/swiftc" -target "$target" -enable-experimental-feature Embedded \
                    -enable-experimental-feature Extern -enable-experimental-feature Volatile \
                    -enable-experimental-feature RawLayout \
                    -no-allocations -wmo -Osize -parse-as-library -module-name "$module" \
                    -I "$modules" -emit-object -o "$dest/$module.o" "$src"/*.swift; then
                    note_gate_failure "W1 embedded composition module $module ($target)"
                fi
            done
            echo "$target: built W1 in Embedded mode; separately compiled platform and composition source roots without allocations"
        else
            note_gate_failure "W1 embedded composition build ($target)"
        fi
    done
elif [ -n "${EMBEDDED_SWIFTC:-}" ]; then
    skip_gate "W1 embedded composition: not run on this host (the swiftq compile queue is not available)"
else
    skip_gate "W1 embedded composition: not run on this host (EMBEDDED_SWIFTC is not set; the composition builds through the swift.org toolchain's SwiftPM --toolchain layout)"
fi

# The deadline, clock and virtualization-header probes boot their timer and
# dispatch machines on the same embedded capability every other execution
# probe above requires: their scripts hard-require EMBEDDED_SWIFTC, which
# run_script_embedded now provisions from the harness-resolved toolchain in
# either queue mode, so nothing about them depends on the operator naming a
# swift.org toolchain any more than the counter, transfer or firmware probes
# do. They stand beside those probes under their own per-gate equipment
# verdicts rather than inside the W1 composition's toolchain conditional,
# where a host whose default compiler is embedded-capable but whose operator
# never set the variable silently lost all six machines' evidence without
# even a skip record.
run_embedded_probe qemu-system-aarch64 "$root/tarwin-time/tests/ArmDeadlineProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-aarch64 "$root/tarwin-time/tests/ArmClockSMPProbe/run.sh" aarch64-none-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-time/tests/X64DeadlineProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-x86_64 "$root/tarwin-time/tests/X64ReferenceTimerProbe/run.sh" x86_64-unknown-none-elf
run_embedded_probe qemu-system-riscv64 "$root/tarwin-time/tests/RvDeadlineProbe/run.sh" riscv64-none-none-eabi
run_embedded_probe qemu-system-aarch64 "$root/tarboot/tests/VHEProbe/run.sh" aarch64-none-none-elf

# Firmware interop probes: tarboot's FirmwareProbe, tarwin-syscall's
# ExecutionProbe and tarwin-device's FirmwarePCI each build a disposable EFI
# application and boot it under QEMU's EDK II firmware, exercising the real
# firmware-table handoff, the syscall boundary and the PCI configuration
# space of the booted machine. They hard-require machine-local harness
# equipment no portable default exists for: the swift.org Embedded toolchain
# (EMBEDDED_SWIFTC), the QEMU firmware data directory (QEMU_FIRMWARE) holding
# the edk2 code and variable-store images of each ISA, and for rv64 the
# built edk2 BaseTools (EDK_BASETOOLS) whose GenFw assembles the RISC-V EFI
# application. The probes invoke their compiler, clang and linkers directly
# through the compiler's bin directory, so the harness materializes that bin
# with compile-queue shims: every compile, assemble and link is queued while
# the firmware machine's execution time stays outside the queue. A host
# without the firmware harness is reported rather than failed, exactly as a
# missing emulator is.
firmware_probe_archs=""
firmware_probe_group_selected=yes
if ! select_gate_group "$root/tarboot/tests/FirmwareProbe/run.sh" "$root/tarwin-syscall/tests/ExecutionProbe/run.sh" "$root/tarwin-device/tests/FirmwarePCI/run.sh" "$root/drivers/virtio/tests/GuestController/run.sh"; then
    firmware_probe_group_selected=
elif [ -n "${EMBEDDED_SWIFTC:-}" ] && [ -n "${QEMU_FIRMWARE:-}" ] &&
    have_swiftq && embedded_toolchain; then
    for fw_arch in aarch64 x86_64 riscv64; do
        case $fw_arch in
            aarch64) fw_qemu=qemu-system-aarch64; fw_code=aarch64; fw_vars=arm; fw_target=aarch64-none-none-elf ;;
            x86_64) fw_qemu=qemu-system-x86_64; fw_code=x86_64; fw_vars=i386; fw_target=x86_64-unknown-none-elf ;;
            riscv64) fw_qemu=qemu-system-riscv64; fw_code=riscv; fw_vars=riscv; fw_target=riscv64-none-none-eabi ;;
        esac
        have "$fw_qemu" || continue
        [ -f "$QEMU_FIRMWARE/edk2-$fw_code-code.fd" ] || continue
        [ -f "$QEMU_FIRMWARE/edk2-$fw_vars-vars.fd" ] || continue
        embedded_swift_capable "$fw_target" || continue
        if [ "$fw_arch" != riscv64 ] && [ -z "$embedded_toolchain_lld_link" ]; then
            continue
        fi
        if [ "$fw_arch" = riscv64 ]; then
            { [ -n "${EDK_BASETOOLS:-}" ] && [ -x "${EDK_BASETOOLS}/Source/C/bin/GenFw" ]; } || continue
        fi
        firmware_probe_archs="$firmware_probe_archs $fw_arch"
    done
    firmware_probe_archs=${firmware_probe_archs# }
fi
if [ -z "$firmware_probe_group_selected" ]; then
    :
elif [ -n "$firmware_probe_archs" ]; then
    # The architecture list is a deliberate word split: one argument per ISA.
    # shellcheck disable=SC2086
    ( export TARWIN_EMBEDDED_COMPILE_QUEUE=yes
      run_script_embedded "$root/tarboot/tests/FirmwareProbe/run.sh" $firmware_probe_archs )
    # shellcheck disable=SC2086
    ( export TARWIN_EMBEDDED_COMPILE_QUEUE=yes
      run_script_embedded "$root/tarwin-syscall/tests/ExecutionProbe/run.sh" $firmware_probe_archs )
    # shellcheck disable=SC2086
    ( export TARWIN_EMBEDDED_COMPILE_QUEUE=yes
      run_script_embedded "$root/tarwin-device/tests/FirmwarePCI/run.sh" $firmware_probe_archs )
    # The virtio guest controller probe boots the VirtioGuest driver sources
    # as an EFI application under the same EDK II firmware harness and drives
    # the emulated virtio-blk controller after ExitBootServices: boot
    # integration evidence of the real driver against a real controller,
    # beside the table, syscall and PCI interop probes above. Its firmware
    # requirements are exactly those of the interop probes, so the
    # architecture selection is reused; its host drive and fixture programs
    # compile through the same queued swiftc shim rather than bypassing the
    # machine-wide queue as ordinary host compiles.
    # The architecture list is a deliberate word split: one argument per ISA.
    # shellcheck disable=SC2086
    ( export TARWIN_EMBEDDED_COMPILE_QUEUE=yes
      run_script_embedded "$root/drivers/virtio/tests/GuestController/run.sh" $firmware_probe_archs )
else
    skip_gate "firmware interop probes (FirmwareProbe, ExecutionProbe, FirmwarePCI) and the virtio guest controller probe: not run on this host (EMBEDDED_SWIFTC, QEMU_FIRMWARE edk2 images, per-ISA QEMU, the swiftq compile queue or a complete embedded toolchain is missing)"
fi

# Measured-boot cold-remount integration: the BlockQTest host harness
# drives QEMU's qtest machine of a q35 PC with an isolated software TPM,
# extends a TRFS verified root into PCR 11 before the encrypted read-only
# mount and replays the PCR value independently, once with a fixture image
# the script builds and once with the checked-in signed system-root corpus
# whose host-test archive is authorized against the same measurement. Both
# are boot-chain integration evidence of the measured mount the booted
# kernel depends on, beside the firmware interop probes above. The harness
# is a macOS host tool and its script hard-requires machine-local equipment
# no portable default exists for: qemu-system-x86_64 for the q35 machine,
# swtpm for the isolated TPM and the host swift for the fixture generator,
# with the tool itself built through the compile queue. A host without them
# is reported rather than failed, exactly as a missing emulator is.
if [ "$(uname -s)" = Darwin ] && have_swiftq && have swift && have qemu-system-x86_64 && have swtpm; then
    if gate_selected "$root/drivers/virtio/Tools/BlockQTest/test-measured-volume.sh"; then
        qtest_scratch=$out/block-qtest
        if run_swiftq swift build --package-path "$root/drivers/virtio/Tools/BlockQTest" \
            --scratch-path "$qtest_scratch" -c release; then
            qtest_bin=$(run_swiftq swift build --package-path "$root/drivers/virtio/Tools/BlockQTest" \
                --scratch-path "$qtest_scratch" -c release --show-bin-path)/BlockQTest
            qtest_qemu=$(command -v qemu-system-x86_64)
            run_script "$root/drivers/virtio/Tools/BlockQTest/test-measured-volume.sh" "$qtest_bin" "$qtest_qemu"
            ( export TARWIN_QTEST_SIGNED_SET=1
              run_script "$root/drivers/virtio/Tools/BlockQTest/test-measured-volume.sh" "$qtest_bin" "$qtest_qemu" )
        else
            note_gate_failure "BlockQTest host tool build"
        fi
    else
        # Both invocations below deselect together: the host tool's build
        # is their preparation, so the selection spares it and the record
        # mirrors the two executions the selection set aside.
        note_gate_deselected "$root/drivers/virtio/Tools/BlockQTest/test-measured-volume.sh"
        note_gate_deselected "$root/drivers/virtio/Tools/BlockQTest/test-measured-volume.sh"
    fi
else
    skip_gate "measured-boot cold-remount qtest: not run on this host (requires macOS with the swiftq compile queue, swift, qemu-system-x86_64 and swtpm)"
fi

# The UEFI platform stand-in's device-tree check is host integration
# evidence of the boot chain's machine description: it compiles the
# stand-in's DeviceTree.swift with the host compiler, builds the tree of a
# synthetic machine and validates its structure and contents. It needs only
# the host swiftc and python3, both machine-local harness equipment detected
# here rather than failed on.
if have swiftc && have python3; then
    run_compile_script "$root/tarboot/uefi/qemu/platform/check-tree.sh"
else
    skip_gate "platform stand-in device-tree check: not run on this host (swiftc or python3 is not on PATH)"
fi

# tarboot's aarch64, x64 and rv64 transfer probes boot tarboot's real UEFI
# application under EDK II and prove the transfer into the stand-in kernel
# on every processor. They read EDK2_CODE/EDK2_VARS as direct image paths; where a
# developer exports only the QEMU_FIRMWARE data directory, the harness
# derives the per-ISA images from its edk2 layout. The probes need mtools,
# openssl, python3, truncate and nice on PATH plus the complete embedded
# toolchain and target-specific linker tools resolved above. Their scripts
# compile with literal tool names and do not know the compile queue, so the
# invocations below use the compile-tool shims: every Swift compile, assemble,
# link and object copy is one machine-wide queue job while only the emulator
# remains ordinary execution time.
transfer_probe_tools=yes
for tool in mformat mcopy mmd openssl python3 truncate nice; do
    if ! have "$tool"; then
        transfer_probe_tools=
    fi
done
if ! select_gate_group "$root/tarboot/tests/AArch64TransferProbe/run.sh" "$root/tarboot/tests/X64TransferProbe/run.sh" "$root/tarboot/tests/RV64TransferProbe/run.sh"; then
    :
elif [ -n "$transfer_probe_tools" ] && have_swiftq && embedded_toolchain; then
    if have qemu-system-aarch64 && [ -n "$embedded_toolchain_lld_link" ] &&
        embedded_swift_capable aarch64-none-none-elf; then
        aarch64_code=
        aarch64_vars=
        if [ -n "${QEMU_FIRMWARE:-}" ]; then
            # The data directory's per-ISA layout is unambiguous, so it
            # wins over EDK2_CODE/EDK2_VARS, which name one image pair for
            # a single ISA at a time.
            aarch64_code=$QEMU_FIRMWARE/edk2-aarch64-code.fd
            aarch64_vars=$QEMU_FIRMWARE/edk2-arm-vars.fd
        fi
        if [ ! -f "$aarch64_code" ]; then
            aarch64_code=${EDK2_CODE:-}
        fi
        if [ ! -f "$aarch64_vars" ]; then
            aarch64_vars=${EDK2_VARS:-}
        fi
        if [ -f "$aarch64_code" ] && [ -f "$aarch64_vars" ]; then
            aarch64_transfer_work=$out/aarch64-transfer
            mkdir "$aarch64_transfer_work"
            ( export EDK2_CODE="$aarch64_code" EDK2_VARS="$aarch64_vars" TARWIN_EMBEDDED_COMPILE_QUEUE=yes
              run_script_embedded "$root/tarboot/tests/AArch64TransferProbe/run.sh" "$aarch64_transfer_work" )
        else
            skip_gate "aarch64 transfer probe: not run on this host (no EDK2_CODE/EDK2_VARS or QEMU_FIRMWARE edk2 aarch64 images)"
        fi
    else
        skip_gate "aarch64 transfer probe: not run on this host (qemu-system-aarch64 is missing, swiftc cannot compile Embedded Swift for aarch64-none-none-elf or the embedded toolchain has no lld-link)"
    fi
    if have qemu-system-x86_64 && [ -n "$embedded_toolchain_lld_link" ] &&
        embedded_swift_capable x86_64-unknown-none-elf; then
        x64_code=
        x64_vars=
        if [ -n "${QEMU_FIRMWARE:-}" ]; then
            # The data directory's per-ISA layout is unambiguous, so it
            # wins over EDK2_CODE/EDK2_VARS, which name one image pair for
            # a single ISA at a time.
            x64_code=$QEMU_FIRMWARE/edk2-x86_64-code.fd
            x64_vars=$QEMU_FIRMWARE/edk2-i386-vars.fd
        fi
        if [ ! -f "$x64_code" ]; then
            x64_code=${EDK2_CODE:-}
        fi
        if [ ! -f "$x64_vars" ]; then
            x64_vars=${EDK2_VARS:-}
        fi
        if [ -f "$x64_code" ] && [ -f "$x64_vars" ]; then
            x64_transfer_work=$out/x64-transfer
            mkdir "$x64_transfer_work"
            ( export EDK2_CODE="$x64_code" EDK2_VARS="$x64_vars" TARWIN_EMBEDDED_COMPILE_QUEUE=yes
              run_script_embedded "$root/tarboot/tests/X64TransferProbe/run.sh" "$x64_transfer_work" )
        else
            skip_gate "x64 transfer probe: not run on this host (no EDK2_CODE/EDK2_VARS or QEMU_FIRMWARE edk2 x64 images)"
        fi
    else
        skip_gate "x64 transfer probe: not run on this host (qemu-system-x86_64 is missing, swiftc cannot compile Embedded Swift for x86_64-unknown-none-elf or the embedded toolchain has no lld-link)"
    fi
    if have qemu-system-riscv64 && [ -n "$embedded_toolchain_llvm_objcopy" ] &&
        [ -n "$embedded_toolchain_llvm_objdump" ] && embedded_swift_capable riscv64-none-none-eabi; then
        rv64_code=
        rv64_vars=
        if [ -n "${QEMU_FIRMWARE:-}" ]; then
            # The data directory's per-ISA layout is unambiguous, so it
            # wins over EDK2_CODE/EDK2_VARS, which name one image pair for
            # a single ISA at a time.
            rv64_code=$QEMU_FIRMWARE/edk2-riscv-code.fd
            rv64_vars=$QEMU_FIRMWARE/edk2-riscv-vars.fd
        fi
        if [ ! -f "$rv64_code" ]; then
            rv64_code=${EDK2_CODE:-}
        fi
        if [ ! -f "$rv64_vars" ]; then
            rv64_vars=${EDK2_VARS:-}
        fi
        if [ -f "$rv64_code" ] && [ -f "$rv64_vars" ]; then
            rv64_transfer_work=$out/rv64-transfer
            mkdir "$rv64_transfer_work"
            ( export EDK2_CODE="$rv64_code" EDK2_VARS="$rv64_vars" TARWIN_EMBEDDED_COMPILE_QUEUE=yes
              run_script_embedded "$root/tarboot/tests/RV64TransferProbe/run.sh" "$rv64_transfer_work" )
        else
            skip_gate "rv64 transfer probe: not run on this host (no EDK2_CODE/EDK2_VARS or QEMU_FIRMWARE edk2 riscv images)"
        fi
    else
        skip_gate "rv64 transfer probe: not run on this host (qemu-system-riscv64 is missing, swiftc cannot compile Embedded Swift for riscv64-none-none-eabi or the embedded toolchain has no llvm-objcopy/llvm-objdump)"
    fi
else
    skip_gate "aarch64/x64/rv64 transfer probes: not run on this host (mtools, openssl, python3, truncate or nice is not on PATH, or the swiftq compile queue and complete embedded toolchain are unavailable)"
fi

# The stop guest boots the conformance guest under QEMU and drives the debug
# image's stop-all stub with LLDB over a serial socket: processors as
# threads, memory and register access, breakpoints, single-stepping and
# interruption of the running machine. LLDB is machine-local harness
# equipment, so the gate reproduces the script's own discovery (TARWIN_LLDB,
# the debugger beside the Swift toolchain, then PATH) and reports the plan
# rather than failing it where no debugger exists.
if ! select_gate_group "$root/conformance/check-stop-guest.sh"; then
    :
else
    lldb_available=
    if [ -n "${TARWIN_LLDB:-}" ] && [ -x "${TARWIN_LLDB}" ]; then
        lldb_available=yes
    elif have swiftc; then
        lldb_resources=$(swiftc -print-target-info 2>/dev/null | sed -n 's/.*"runtimeResourcePath": "\(.*\)".*/\1/p')
        if [ -n "$lldb_resources" ] && [ -x "$lldb_resources/../../bin/lldb" ]; then
            lldb_available=yes
        fi
    fi
    if [ -z "$lldb_available" ] && have lldb; then
        lldb_available=yes
    fi
    if [ -n "$lldb_available" ] && [ -n "$guest_archs" ] && have timeout && have nice; then
        # The architecture list is a deliberate word split: one argument per ISA.
        # shellcheck disable=SC2086
        select_embedded_archs $guest_archs
        if [ -n "$embedded_missing_archs" ]; then
            skip_gate "stop guest: not run for $embedded_missing_archs on this host (swiftc cannot compile that ISA's Embedded Swift target)"
        fi
        if [ -n "$embedded_selected_archs" ]; then
            ( export TARWIN_GUEST_ARCHS="$embedded_selected_archs"; run_script_embedded "$root/conformance/check-stop-guest.sh" )
        fi
    else
        skip_gate "stop guest: not run on this host (no LLDB, QEMU system emulator, timeout or nice)"
    fi
fi

# The Metal presentation guest builds the metal-integration checker against
# this Mac's Metal queue and runs it inside the monitor harness on each ISA.
# It names all three ISAs unconditionally, so like the GPU guest it gates on
# the host covering every emulator; the host Metal queue makes it a
# macOS-only integration path.
if ! select_gate_group "$root/conformance/check-metal-guest.sh"; then
    :
elif [ "$(uname -s)" = Darwin ] && have qemu-system-aarch64 && have qemu-system-x86_64 && have qemu-system-riscv64 && have timeout && have nice; then
    select_embedded_archs aarch64 x64 rv64
    if [ -z "$embedded_missing_archs" ]; then
        run_script_embedded "$root/conformance/check-metal-guest.sh"
    else
        skip_gate "metal guest: not run on this host (swiftc cannot compile Embedded Swift for $embedded_missing_archs)"
    fi
else
    skip_gate "metal guest: not run on this host (requires macOS with a Metal queue, all three QEMU system emulators, timeout and nice)"
fi


# Verdict summary. The gates above are independent evidence: a failing one
# never prevented the rest, so the run ends with the accounting rather than
# at the first failure. Executed gates are those the host's emulators,
# toolchains and machine-local equipment actually ran; the "not run on this
# host" lines interleaved above are machine-local absence, never failures.
# Any recorded failure is a failing verdict of the tree under test: list
# every one and exit nonzero so the root integration gate fails as a whole.
# If accounting itself could not be written, even in one subshell, none of
# those counts is evidence: report the harness failure rather than letting
# partial files pass for a complete verdict.

# write_verdict_report <run verdict> writes the machine-readable accounting
# TARWIN_VERDICT_REPORT names, in the tab-separated format the header
# documents. The records are the accounting files exactly as the gates
# wrote them — one row per record, never a per-gate unification that would
# hide a composite gate's partial evidence. A write the operator named but
# the run cannot complete fails closed: automation consuming the report
# must never read a missing or truncated file as a green run.
write_verdict_report() {
    [ -n "${TARWIN_VERDICT_REPORT:-}" ] || return 0
    report_path=$TARWIN_VERDICT_REPORT
    report_verdict=$1
    if [ -d "$report_path" ]; then
        echo "platform-tests.sh: cannot write the verdict report $report_path" >&2
        return 1
    fi
    report_directory=$(dirname -- "$report_path") || {
        echo "platform-tests.sh: cannot write the verdict report $report_path" >&2
        return 1
    }
    report_name=$(basename -- "$report_path") || {
        echo "platform-tests.sh: cannot write the verdict report $report_path" >&2
        return 1
    }
    report_temporary=$(mktemp "$report_directory/.${report_name}.verdict.XXXXXX") || {
        echo "platform-tests.sh: cannot write the verdict report $report_path" >&2
        return 1
    }
    # Build the complete document beside the destination and rename it only
    # after every record has been written. Directly truncating the named
    # report would let automation concurrently consume a prefix as a complete
    # verdict; the sibling plus rename keeps the old complete report or the
    # new complete report visible at the path, never a partial one. The
    # temporary and destination are in one directory, so the rename cannot
    # degenerate into a copy across filesystems.
    if (
        printf '# tarwin platform-tests verdict report\tv1\n'
        printf 'run\t%s\n' "$report_verdict"
        if [ "$report_verdict" != harness-error ]; then
            printf 'counts\texecuted=%s\tskipped=%s\tdeselected=%s\tfailed=%s\n' \
                "$gates_executed" "$gates_skipped" "$gates_deselected" "$gates_failed"
            for report_kind in executed failed skipped deselected; do
                # The failure accounting file is gate-failures while the
                # report record kind is failed: the records are the run's
                # verdict accounting, and a failing run whose report never
                # names which gate failed would carry the verdict without
                # the evidence automation reads the report for.
                report_kind_file=$out/gate-$report_kind
                if [ "$report_kind" = failed ]; then
                    report_kind_file=$out/gate-failures
                fi
                if [ -f "$report_kind_file" ]; then
                    while IFS= read -r report_gate; do
                        printf 'record\t%s\t%s\n' "$report_kind" "$report_gate"
                    done < "$report_kind_file"
                fi
            done
        fi
    ) > "$report_temporary" 2>/dev/null &&
        [ -s "$report_temporary" ] &&
        mv -f -- "$report_temporary" "$report_path" 2>/dev/null &&
        [ -f "$report_path" ] && [ -s "$report_path" ]; then
        verdict_report_finalized=yes
        return 0
    fi
    rm -f "$report_temporary"
    echo "platform-tests.sh: cannot write the verdict report $report_path" >&2
    return 1
}

if [ ! -f "$out/gate-accounting-writes-ok" ]; then
    echo "platform-tests.sh: gate verdict accounting could not be written" >&2
    echo "platform-tests.sh: the run carries no reliable evidence" >&2
    # Even the harness-error report is evidence automation needs: the run
    # exits nonzero either way, so a failed report write adds only its
    # diagnostic to the harness failure rather than changing the verdict.
    gates_executed=0 gates_skipped=0 gates_deselected=0 gates_failed=0
    write_verdict_report harness-error || true
    exit 1
fi
gates_executed=0
if [ -f "$out/gate-executed" ]; then
    gates_executed=$(wc -l < "$out/gate-executed" | tr -d ' ')
fi
gates_skipped=0
if [ -f "$out/gate-skipped" ]; then
    gates_skipped=$(wc -l < "$out/gate-skipped" | tr -d ' ')
fi
gates_deselected=0
if [ -f "$out/gate-deselected" ]; then
    gates_deselected=$(wc -l < "$out/gate-deselected" | tr -d ' ')
fi
gates_selection=
if [ "$gates_deselected" -ne 0 ]; then
    gates_selection=", $gates_deselected gate(s) deselected by TARWIN_GATE_SELECT"
fi
# A selection that reached no gate is harness breakage of the same kind as
# an unset harness variable: the operator or the automation mistyped a
# selector or named a gate since renamed, and every gate was set aside, so
# the run carries no evidence at all. A green exit there would read as a
# passing validation while executing nothing — worse than a failure,
# because the automation relying on the selection loses its coverage
# silently. Report it as a failing verdict of the run rather than of the
# tree under test: the diagnostic names the selection, and the nonzero exit
# is the run's own, exactly like the gate-failure path below.
selection_vacuous=
if [ -n "${TARWIN_GATE_SELECT:-}" ] && [ ! -f "$out/gate-selection-reached" ]; then
    selection_vacuous=yes
    echo "platform-tests.sh: TARWIN_GATE_SELECT='$TARWIN_GATE_SELECT' reached no gate this harness knows (mistyped selector or renamed gate); the run executed nothing and carries no evidence" >&2
fi
gates_failed=0
if [ -s "$out/gate-failures" ]; then
    gates_failed=$(wc -l < "$out/gate-failures" | tr -d ' ')
fi
# The machine-readable report carries the run's verdict before either human
# summary below: a failed report write fails the run closed even on a
# green tree, because the operator naming the report is automation whose
# evidence the write itself is.
run_verdict=passed
if [ "$gates_failed" -ne 0 ] || [ -n "$selection_vacuous" ]; then
    run_verdict=failed
fi
if ! write_verdict_report "$run_verdict"; then
    exit 1
fi
if [ -s "$out/gate-failures" ]; then
    echo "platform-tests.sh: $gates_failed of $gates_executed executed gate(s) failed ($gates_skipped gate(s) skipped for missing host equipment$gates_selection):" >&2
    while IFS= read -r gate_failure; do
        echo "  $gate_failure" >&2
    done < "$out/gate-failures"
    exit 1
fi
echo "platform-tests.sh: $gates_executed gate(s) executed, $gates_skipped gate(s) skipped for missing host equipment$gates_selection, none failed"
[ -z "$selection_vacuous" ]
