import DocKit

/// DocKit conversion of `TA-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-017 — Lifecycle scheduler/I/O projection carries the process standing's inherited realtime…", path: "tarwin/decisions/ta/ta-017-lifecycle-scheduler-i-o-projection-carries-the-process-11c4525d")
enum DecisionTA017LifecycleSchedulerIOProjectionCarries11C4525D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle scheduler/I/O projection carries the process standing's inherited realtime reservation cap alongside CPU share, QoS, I/O rank, freeze and termination state. It is level state republished by the same standing drain, not a reservation or usage counter; scheduler admission combines the projected cap with the job-side aggregate it owns.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        JT-010 makes the object job tree authoritative for the inherited cap, but a scheduler consumer keyed by process koid still could not read that policy without walking job ancestry or adding a second publication path. Carrying it in the existing projection preserves the exact bounded publication edge and lock ordering while keeping mutable reservation accounting outside lifecycle, where the scheduler can replace it atomically with its own cluster admission. Test: `LifecyclePolicyProjectionTests.testRealtimeLimitProjectsFromStanding`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3130, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
