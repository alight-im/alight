import DocKit

/// DocKit conversion of `EX-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-072 — Worker-generated TCP initial sequence numbers use the monotonic four-microsecond clock…", path: "tarwin/decisions/ex/ex-072-worker-generated-tcp-initial-sequence-numbers-use-the-3d23eb5c")
enum DecisionEX072WorkerGeneratedTcpInitialSequenceNumbers3D23EB5C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Worker-generated TCP initial sequence numbers use the monotonic four-microsecond clock plus the high 32 bits of HMAC-SHA256 over the local and remote tuple, keyed by a fresh 128-bit worker secret. This applies to endpoint connects and listener SYN/ACKs; lower-level callers supplying explicit sequence numbers retain that responsibility.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 9293 section 3.4.1 requires clock-driven ISNs and recommends a secret tuple PRF to prevent off-path prediction. Koid-derived sequences expose future values, while independently random values alone do not provide the required clock-based selection.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 764, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
