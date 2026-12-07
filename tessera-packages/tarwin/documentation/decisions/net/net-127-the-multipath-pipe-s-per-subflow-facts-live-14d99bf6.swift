import DocKit

/// DocKit conversion of `NET-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-127 — The multipath pipe's per-subflow facts live in MpSubflowFacts, fixed owner-supplied…", path: "tarwin/decisions/net/net-127-the-multipath-pipe-s-per-subflow-facts-live-14d99bf6")
enum DecisionNET127TheMultipathPipeSPerSubflow14D99BF6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multipath pipe's per-subflow facts live in `MpSubflowFacts`, fixed owner-supplied words formatted at pipe creation beside the integrity registry. One ten-word entry per registrable subflow carries the subflow id, retryable reset-obligation bits and the exact MP_FAIL/removal-probe exchange state, including deadlines, intervals, attempts and activity generation. Insertion happens at subflow registration and removal drops every fact before the id can be reused, so correct pipe geometry never fills or grows the table; insertion failure is owner-memory corruption rather than wire pressure. The wire-visible retry, fallback, withdrawal and removal-probe behavior is unchanged. The typed control-event FIFO and ADD_ADDR echo queue remain hosted wire-order composition data rather than per-subflow mechanism state. `MpFactsStore` is the intermediate hosted owner until the whole pipe layout exists, and `MpFacts` compiles allocation-free for all three targets.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-122 through NET-126 converted stream, scheduler and pending-assignment storage, but the pipe still keyed reset obligations, checksum-fallback exchanges, removal probes and address ids in hosted dictionaries and sets. That state is connection mechanism memory whose size is already bounded by the integrity registry; lazy growth hid exact occupancy and made kernel-profile conversion impossible. A fixed table indexed by registration capacity preserves the protocol state machine while making memory geometry and lifetime exact. Tests: `MpSubflowFacts` fixed-capacity, exchange, probe and reuse cases plus pipe behavior; allocation-free compile in `check-kernel-profile.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 52, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
