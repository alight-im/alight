import DocKit

/// DocKit conversion of `EX-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-100 — Receive train splitting is keyed on the driver’s report, not the interface…", path: "tarwin/decisions/ex/ex-100-receive-train-splitting-is-keyed-on-the-driver-7ae68dbd")
enum DecisionEX100ReceiveTrainSplittingIsKeyedOn7AE68DBD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Receive train splitting is keyed on the driver’s report, not the interface registration: a completion whose offload flags carry UDP segmentation with a nonzero segment size makes the frame a coalesced train, which the worker pass splits into independent wire packets before endpoint demux. The same frame without the report is one ordinary input.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 does not say which entity decides that a frame is coalesced. The driver alone knows what it did, and the ring wire format already validates the report’s shape, so re-checking interface capabilities per frame could only mask a driver bug as silent corruption: a merged payload is never a valid singleton datagram. Splitting inside the worker pass preserves RSS flow affinity — the whole train steers by its header tuple into one lane, keeping per-flow input order exactly as uncoalesced traffic would.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 890, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
