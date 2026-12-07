import DocKit

/// DocKit conversion of `TS-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-051 — QoS-implied timer tolerance gives Deadline strict zero slack, maps UserInteractive to…", path: "tarwin/decisions/ts/ts-051-qos-implied-timer-tolerance-gives-deadline-strict-zero-59fe128d")
enum DecisionTS051QosImpliedTimerToleranceGivesDeadline59FE128D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        QoS-implied timer tolerance gives Deadline strict zero slack, maps UserInteractive to the 1 ms interactive cap, UserInitiated/Default/Utility to the 5 ms standard cap, and Background/Idle to the 10%-of-interval background cap (still at most 1 s). Explicit caller slack only tightens these caps.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §17.2 specifies exact caps only for UserInteractive, Default and Background, leaving the other classes unassigned; nearest-band mapping avoids inventing a looser contract, while Deadline needs zero slack because §12.11 binds release jitter to 20 µs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 877, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
