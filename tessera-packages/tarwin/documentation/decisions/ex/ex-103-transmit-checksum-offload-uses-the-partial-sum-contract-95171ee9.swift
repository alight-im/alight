import DocKit

/// DocKit conversion of `EX-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-103 — Transmit checksum offload uses the partial-sum contract: a checksum-capable interface…", path: "tarwin/decisions/ex/ex-103-transmit-checksum-offload-uses-the-partial-sum-contract-95171ee9")
enum DecisionEX103TransmitChecksumOffloadUsesThePartial95171EE9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transmit checksum offload uses the partial-sum contract: a checksum-capable interface receives UDP frames whose checksum field carries only the pseudo-header sum, and the hardware completes it over header and payload. Encoding is exact per frame — only UDP is partial-encoded, the TX publication marks bit 1 only for protocol-17 frames of a checksum-capable interface, and loopback-kind interfaces never offload because their frames are validated entirely in software.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 names checksum as a hardware offload without fixing the driver contract. The pseudo-header partial sum is the only encoding that lets hardware finish without re-parsing addresses, and marking must be tied to actual encoding state rather than interface capability alone: a full-checksummed frame carrying the bit would be corrupted by hardware finalization. Per-interface worker composition makes the decision exact because every egress of one worker leaves through one interface.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 893, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
