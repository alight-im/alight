import DocKit

/// DocKit conversion of `EX-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-101 — Receive checksum-offload consumption happens inside the wire decoder, not around it…", path: "tarwin/decisions/ex/ex-101-receive-checksum-offload-consumption-happens-inside-the-8c3794da")
enum DecisionEX101ReceiveChecksumOffloadConsumptionHappensInside8C3794DA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Receive checksum-offload consumption happens inside the wire decoder, not around it: decodeUdp skips only the checksum comparison when the driver’s completion reported validation, while every structural check — length, fragmentation, options, port shape — still applies. The report threads verbatim from ring completion through the worker pass and inputDatagram into the mailbox decode.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 does not say where checksum-offload consumption lives. Validation inside decodeUdp already exists as the software-always path; skipping it there is the smallest change that cannot weaken any other wire check, and threading the driver report rather than re-deriving capability state keeps one authoritative fact per frame. A checksum-invalid frame the driver never validated still fails decoding before demux, so no error generation can answer a packet that was never valid UDP.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 891, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
