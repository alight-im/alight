import DocKit

/// DocKit conversion of `TJ-006` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TJ-006 — When swiftqd dies, queued state is cleanly lost and clients are told loudly, rather…", path: "tarwin/decisions/tj/tj-006-when-swiftqd-dies-queued-state-is-cleanly-lost-ac1d0762")
enum DecisionTJ006WhenSwiftqdDiesQueuedStateIsAC1D0762 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When swiftqd dies, queued state is cleanly lost and clients are told loudly, rather than persisting the queue across restarts
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Persisted queues resurrect commands whose submitter, working directory or machine state may be gone, and replay-after-crash semantics hide corruption. Broken connections are unambiguous; the CLI reports the job id and log path and exits nonzero, so the caller decides what to rerun. Jobs already running survive with their output in their per-job log files
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 13, in the Tessera implementation decision log.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
