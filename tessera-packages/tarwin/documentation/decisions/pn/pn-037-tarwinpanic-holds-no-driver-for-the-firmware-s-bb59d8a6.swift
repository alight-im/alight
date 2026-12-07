import DocKit

/// DocKit conversion of `PN-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-037 — TarwinPanic holds no driver for the firmware's persistent error store of §28.4 rule 2.", path: "tarwin/decisions/pn/pn-037-tarwinpanic-holds-no-driver-for-the-firmware-s-bb59d8a6")
enum DecisionPN037TarwinpanicHoldsNoDriverForTheBB59D8A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinPanic` holds no driver for the firmware's persistent error store of §28.4 rule 2. The store is `tarwin-trace`'s `ErstStore` (its decision OB-048), which the composition hands to the record writer as its mirror step inside `PanicPlatform.writeRecord`; the sequence learns only whether the record reached RAM alone or the firmware store as well (`PanicRecordOutcome`). A driver this package landed for the same store (request #3214, chunked records under identifiers of its own) is withdrawn. `tests/HostedPanic` runs the sequence with a modelled firmware store: the record a panic leaves is collected from the store after the reserved RAM is lost, and a store that never answers or is full costs the panic a bounded wait and leaves the RAM record and the reset as they were.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PN-001: §28.4 owns the record, and one store must have one framing; two drivers writing different records under different identifiers into the same firmware store would each leave what the other never collects or clears. The mirror runs after the other CPUs are stopped and before the reset, with the hardware watchdog on its last service, so what §30 needs from it is that it is bounded, which the hosted run shows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2801, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
