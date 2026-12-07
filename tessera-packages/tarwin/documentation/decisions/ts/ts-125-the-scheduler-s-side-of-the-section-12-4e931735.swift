import DocKit

/// DocKit conversion of `TS-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-125 — The scheduler's side of the section 12.11 targets: a run queue stamps a thread when it…", path: "tarwin/decisions/ts/ts-125-the-scheduler-s-side-of-the-section-12-4e931735")
enum DecisionTS125TheSchedulerSSideOfThe4E931735 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The scheduler's side of the section 12.11 targets: a run queue stamps a thread when it wakes (a wake-up, a receiver taken off its wait, a caller made ready by its reply) with the instant the wake-up was owed, `wake(_:now:owedAt:)` taking an earlier instant such as a timer's deadline, and `SchedulerHeart` reports one `SchedulerMeasure.wakeToRunning` through `SchedulerMachine.schedulerMeasure` when that thread first runs, after its frame is restored and its accounting run is open. The stamp travels with a migration. `SchedulerTargetMachine` wraps a machine and records, on the composition's clock, wake-up to running for `UserInteractive` and release to running for `Deadline` threads, and the time from the context-switch event to the incoming accounting run for thread switches, within or between processes as the composition says. `SchedulerTargetMeter` keeps the four distributions in 1,872 words the composer pins: 16 buckets per power of two up to 2^32 ns, a percentile answered with its bucket's upper edge and a mean rounded up. `report().misses(of:)` holds them to the table; a target with no sample counts as missed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.11 states targets as percentiles on the reference device and section 34 measures them, but nothing in the scheduler said when a woken thread ran. The measure is a hook of its own with an empty default, not a new `SchedulerEvent` case, because the trace package consumes that enum exhaustively and the measure is not a trace record. It is taken after the restore so a machine reading its clock reads the instant the thread runs; the scheduler's own `now` would leave the switch out. A server a caller donated to, which was executing, does not wake and is not stamped. The choice of the thread belongs to wake-up to running, not to the switch cost, so the switch is timed from the committed switch. Fixed buckets make recording cost the same after any number of samples (16 million first, then about 0.1 µs a record on a debug build) with no allocation; the upper edge and the rounding up mean an answer is never below the true figure and at most 6.25% above it, so a target reported met is met. The meter is a handle on words, as the placement board is: as a 15 KiB value it was copied to the stack by every borrow (30 KiB in one frame under `bootstrap-stack.sh`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2462, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
