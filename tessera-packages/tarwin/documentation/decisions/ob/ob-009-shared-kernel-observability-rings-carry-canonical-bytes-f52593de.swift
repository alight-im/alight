import DocKit

/// DocKit conversion of `OB-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-009 — Shared kernel observability rings carry canonical bytes, never Swift object layout.", path: "tarwin/decisions/ob/ob-009-shared-kernel-observability-rings-carry-canonical-bytes-f52593de")
enum DecisionOB009SharedKernelObservabilityRingsCarryCanonicalF52593DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shared kernel observability rings carry canonical bytes, never Swift object layout. A kernel trace slot is 32 bytes (version, kind, six zero bytes, little-endian Monotonic time, subject and value); a kernel log slot is 288 bytes (version, category, level, truncation flag, length, zeroed reserved fields, Monotonic time and exactly 256 payload bytes, zero after the message length). Producers publish only after a whole slot and consumers reject noncanonical bytes without advancing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin sections 28.1 and 28.2 require rings shared with services but do not define their wire representation. Swift struct layout is compiler- and alignment-dependent and cannot be the kernel/service boundary. Fixed canonical records preserve the no-allocation producer path, exact train-private decoding and protection against leaking reused payload bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 399, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
