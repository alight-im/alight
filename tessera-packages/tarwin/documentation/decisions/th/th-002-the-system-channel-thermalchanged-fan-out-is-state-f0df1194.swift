import DocKit

/// DocKit conversion of `TH-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TH-002 — The System-channel thermalChanged fan-out is state propagation, not a transition…", path: "tarwin/decisions/th/th-002-the-system-channel-thermalchanged-fan-out-is-state-f0df1194")
enum DecisionTH002TheSystemChannelThermalchangedFanOutF0DF1194 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The System-channel `thermalChanged` fan-out is state propagation, not a transition journal: only a change of the visible band creates a publication generation, subscribers registered later start caught up because `Power.read` is the synchronous source of the state already in force, pending channels are offered only the newest state in bounded drain batches, a backpressured channel goes to the ring tail, intervening generations coalesce, and a gone channel is retired without waiting for process teardown.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.4 rule 2 says processes see the thermal state, not every sample or evaluation. A queue of stale transitions would grow with thermal history and make one slow consumer delay every newer state; coalescing is exact because a later band supersedes an earlier one. Fair tail retry prevents one full channel ring from starving the rest, while immediate retirement keeps a dead channel's fixed slot from being held until an unrelated process exit pass.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3044, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
