import DocKit

/// DocKit conversion of `EX-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-090 — Retransmission of an already published mapping preserves its immutable coverage.", path: "tarwin/decisions/ex/ex-090-retransmission-of-an-already-published-mapping-preserves-322045f4")
enum DecisionEX090RetransmissionOfAnAlreadyPublishedMapping322045F4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Retransmission of an already published mapping preserves its immutable coverage. When MTU or option space shrinks, TCP retransmits the mapped payload as contiguous fragments: the first fragment repeats the original DSN, subflow sequence, length and checksum computed over the original full flight, while later fragments inside the published span carry no fresh mapping. Zero-window probes likewise repeat the original MP_CAPABLE or DSS coverage instead of narrowing the mapping to the probe byte.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.3.1 makes a mapping fixed once declared and explicitly permits one mapping to cover many packets; section 3.3.6 still requires retransmission of the original data on the original subflow. Shortening the mapping or checksumming only a fragment would violate both the immutable binding and the checksum contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 782, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
