import DocKit

/// DocKit conversion of `AX-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-038 — x64 MMIO primitives operate only on naturally aligned canonical kernel-half virtual…", path: "tarwin/decisions/ax/ax-038-x64-mmio-primitives-operate-only-on-naturally-aligned-c10a4716")
enum DecisionAX038X64MmioPrimitivesOperateOnlyOnC10A4716 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 MMIO primitives operate only on naturally aligned canonical kernel-half virtual addresses after the memory composition has published device memory. Each primitive performs exactly one scalar access of its named width; loads use the assembly boundary's speculation fence and stores use its ordering fence. No width is synthesized from smaller accesses, no physical-to-virtual translation is guessed, and device acknowledgment remains the device contract rather than a fabricated primitive result.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.3 requires device-memory MMIO but does not define the architecture primitive boundary. Driver compositions otherwise had exported x64 assembly with no typed Swift boundary, which would invite raw-pointer reimplementation. Exact-width operations preserve device semantics because multi-register devices may respond differently to fragmented or combined access; kernel-half validation rejects user addresses before the instruction boundary without pretending the architecture can know platform MMIO physical topology.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1724, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
