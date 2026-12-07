import DocKit

/// DocKit conversion of `AA-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-086 — aarch64 data-cache maintenance derives its line stride from CTR_EL0.DminLine as four…", path: "tarwin/decisions/aa/aa-086-aarch64-data-cache-maintenance-derives-its-line-stride-445db942")
enum DecisionAA086Aarch64DataCacheMaintenanceDerivesIts445DB942 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 data-cache maintenance derives its line stride from CTR_EL0.DminLine as four bytes shifted by that field, never a guessed line size. Clean and flush accept any nonempty representable byte range and maintain every touched line in ascending address order to the point of coherence; invalidate is admitted only for a whole-line ownership span because it discards dirty bytes without writeback. Every malformed, empty, overflowing or non-power-of-two-stride input is refused before maintenance.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Non-coherent device and control memory require exact cache maintenance, but partial-line invalidation destroys bytes outside the caller's range while clean and flush preserve them. Distinguishing the operations at validation makes the destructive case explicit instead of hiding it behind one range primitive. Barriers around the freestanding assembly sequence order CPU writes before publication and completion before the device-visible operation or later CPU reads. Tests: `CacheMaintenanceTests`; QEMU evidence: `CacheMaintenanceProbe`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 94, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
