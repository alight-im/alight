import DocKit

/// DocKit conversion of `EX-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-106 — Transmit checksum offload for TCP uses the same pseudo-header partial contract as UDP…", path: "tarwin/decisions/ex/ex-106-transmit-checksum-offload-for-tcp-uses-the-same-8ca089ed")
enum DecisionEX106TransmitChecksumOffloadForTcpUses8CA089ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Transmit checksum offload for TCP uses the same pseudo-header partial contract as UDP, stamped onto each path once at construction or adoption: outbound connects, listener promotions (including SYN/ACK encoding), and MPTCP join mints. Offload state is never connection identity — TcpPath equality excludes it. Resets encode partial through the same contract.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 names checksum as a hardware offload without transport-specific exceptions. Stamping at construction is the only seam that keeps encoding state exact: every TCP frame of a connection leaves through one interface in this composition, and a frame whose checksum field does not match its offload marking would be corrupted by hardware finalization or dropped by software validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 896, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
