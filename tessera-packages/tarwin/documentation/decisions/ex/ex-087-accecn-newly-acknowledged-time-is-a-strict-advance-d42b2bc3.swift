import DocKit

/// DocKit conversion of `EX-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-087 — AccECN newly-acknowledged time is a strict advance in the highest echoed send timestamp…", path: "tarwin/decisions/ex/ex-087-accecn-newly-acknowledged-time-is-a-strict-advance-d42b2bc3")
enum DecisionEX087AccecnNewlyAcknowledgedTimeIsAD42B2BC3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AccECN newly-acknowledged time is a strict advance in the highest echoed send timestamp observed on acceptable ACKs. The active SYN/ACK's echo initializes that high-water mark. A cumulative-duplicate ACK with a newer echo is not superseded, so its ACE feedback is decoded with zero newly acknowledged bytes; the same or older echo remains ignored. This freshness decoding applies during loss recovery as well.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 9768 Appendix A defines timestamp comparison as the tie-break when an ACK acknowledges no new bytes, but leaves the exact accounting implementation-dependent. The echoed send timestamp is the only wire fact that measures newly covered forward-path time; using a monotonic high-water mark avoids reordered ACKs winding AccECN feedback backward.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 779, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
