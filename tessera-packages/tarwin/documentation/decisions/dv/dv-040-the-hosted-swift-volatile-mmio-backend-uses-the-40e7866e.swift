import DocKit

/// DocKit conversion of `DV-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-040 — The hosted Swift volatile MMIO backend uses the toolchain's experimental…", path: "tarwin/decisions/dv/dv-040-the-hosted-swift-volatile-mmio-backend-uses-the-40e7866e")
enum DecisionDV040TheHostedSwiftVolatileMmioBackend40E7866E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted Swift volatile MMIO backend uses the toolchain's experimental `_Volatile.VolatileMappedRegister` for the single device-memory load/store and public `atomicMemoryFence` operations for ordering: acquire reads fence after the volatile load, release writes fence before the volatile store, and ordered accesses use a full fence on both edges. The backend validates natural alignment and range even when called without `Registers`, rejects impossible address extents, and performs native-endian accesses because all Tarwin target architectures are little-endian.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §9.2 requires exact ordered MMIO operations from the Swift device-access interface. `_Volatile` is the only Swift primitive that prevents elimination and preserves one exact-width access; pairing it with fences is conservative and semantically at least as strong as the declared edge. Backend-local validation is defense in depth against unsafe misuse, since the protocol itself cannot make an out-of-range raw address impossible.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1148, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
