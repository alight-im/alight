import DocKit

/// DocKit conversion of `DV-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-036 — MMIO ordering in the Swift register interface is relaxed, acquire, release or ordered.", path: "tarwin/decisions/dv/dv-036-mmio-ordering-in-the-swift-register-interface-is-3bc3d28d")
enum DecisionDV036MmioOrderingInTheSwiftRegister3BC3D28D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MMIO ordering in the Swift register interface is `relaxed`, `acquire`, `release` or `ordered`. Relaxed operations are still volatile indivisible device-memory accesses; acquire applies only to reads, release only to writes, and ordered carries both edges. Register definitions are naturally aligned whole-width accesses, the wrapper never synthesizes wider/narrower accesses, and access width must match both the definition and the typed operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §9.2 requires typed register blocks with declared orderings but does not name the ordering algebra or validation rules. The acquire/release split is the smallest ordering model drivers need for DMA and doorbell publication; direction restrictions prevent meaningless combinations. Refusing width synthesis is required because hardware registers often have width-specific side effects.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1144, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
