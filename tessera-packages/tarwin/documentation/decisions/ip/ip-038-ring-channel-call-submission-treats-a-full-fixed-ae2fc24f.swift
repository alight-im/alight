import DocKit

/// DocKit conversion of `IP-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-038 — Ring Channel.call submission treats a full fixed endpoint transaction table or…", path: "tarwin/decisions/ip/ip-038-ring-channel-call-submission-treats-a-full-fixed-ae2fc24f")
enum DecisionIP038RingChannelCallSubmissionTreatsAAE2FC24F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ring Channel.call submission treats a full fixed endpoint transaction table or unavailable completion reservation as ring capacity backpressure before ownership moves. Once activation succeeds, even a synchronous channel-write failure finishes the reserved Service completion exactly once inside capture and wakes one port waiter per newly deliverable ordered packet; the submission record is then acknowledged rather than completed a second time by the ring interpreter.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 10.5 requires bounded ring backpressure and exactly-once completion, while section 16.4 makes Channel.call asynchronous but does not distinguish pre-ownership resource pressure from post-ownership transport failure. This split preserves the ring's retry semantics only for state that can still be abandoned atomically; after activation the caller already owns a Service operation, so write failure must be its completion rather than an unacknowledged or double-completed submission.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1415, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
