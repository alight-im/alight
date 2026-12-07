import DocKit

/// DocKit conversion of `EX-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-105 — Receive checksum-offload consumption applies to TCP exactly as to UDP: the drivers…", path: "tarwin/decisions/ex/ex-105-receive-checksum-offload-consumption-applies-to-tcp-095a2dd3")
enum DecisionEX105ReceiveChecksumOffloadConsumptionAppliesTo095A2DD3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Receive checksum-offload consumption applies to TCP exactly as to UDP: the drivers report skips only the checksum comparison in tcpSegment, never any structural validation — fragmentation, header shape, option layout and IP-level checks all still apply.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 names checksum as a hardware offload for received traffic without transport-specific exceptions. TCP checksum validation already lived inside the decoder, so consumption belongs there as a skip of exactly the proven comparison; a parallel validator would duplicate structural work and could disagree with the decoder on edge cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 895, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
