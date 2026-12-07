import DocKit

/// DocKit conversion of `EX-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-109 — Contiguous endpoint zero-copy transmit applies first to one nonempty, MTU-sized UDP…", path: "tarwin/decisions/ex/ex-109-contiguous-endpoint-zero-copy-transmit-applies-first-to-a303269f")
enum DecisionEX109ContiguousEndpointZeroCopyTransmitAppliesA303269F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Contiguous endpoint zero-copy transmit applies first to one nonempty, MTU-sized UDP Buffer: composition checksums the payload in place, group-pins it with the kernel-owned IP/UDP header as the first EX-108 scatter vector, and the worker publishes the exact-sum vector list. The endpoint operation completes only after bridge transmit completion releases the pin; cancellation therefore completes Cancelled no earlier than pin release, preserving the LibTessera memory-validity rule. Publication refusal or in-flight loss still completes an uncancelled UDP send successfully because datagram loss is invisible, while corked, empty, multi-vector, oversized, sendMany and TCP sends remain copy-mode.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires pinned zero-copy large sends and LibTessera §2.4 requires referenced memory to remain valid and unmodified until completion, but neither defines how endpoint memory becomes DMA vectors. UDP is the safe first owner because datagrams are never retransmitted; the header-first vector composition reuses EX-108 without a new wire format, and deferring completion until bridge release is the narrowest ordering that makes pin lifetime observable-correct. TCP remains excluded because retransmission ownership until acknowledgment is a separate decision.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 899, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
