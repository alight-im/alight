import DocKit

/// DocKit conversion of `ST-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-032 — The block scheduler implements the §20.2 one-in-flight latency target by admitting at…", path: "tarwin/decisions/st/st-032-the-block-scheduler-implements-the-20-2-one-b884d0f8")
enum DecisionST032TheBlockSchedulerImplementsThe20B884D0F8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The block scheduler implements the §20.2 one-in-flight latency target by admitting at most one Utility or Background request at a time to each hardware queue. That admission limit never applies to Default, UserInitiated, UserInteractive or Deadline work: in particular UserInitiated remains dispatchable while one low-class request is in flight, because otherwise it could not bypass queued Utility/Background work as required.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The target says a UserInteractive read waits behind at most one in-flight request "behind lower classes" but does not define whether Default is one of those classes. Treating the two classes explicitly named for bypass as the admission-limited classes preserves the interactive bound without reducing ordinary Default queue-depth throughput to serial I/O. A limit applied to UserInitiated would invert the explicit bypass rule rather than implement it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1390, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
