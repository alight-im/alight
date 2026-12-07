import DocKit

/// DocKit conversion of `AR-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-010 — rv64 processor-feature validation consumes a fixed six-word discovery snapshot: format…", path: "tarwin/decisions/ar/ar-010-rv64-processor-feature-validation-consumes-a-fixed-six-575571a0")
enum DecisionAR010Rv64ProcessorFeatureValidationConsumesA575571A0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 processor-feature validation consumes a fixed six-word discovery snapshot: format version, three extension presence words, the exact `sbi_get_spec_version` return and an mmu-type bitmask. The port owns the extension bit numbering and validates the decomposed RVA23 user-profile closure plus Tarwin's mandatory supervisor facts as one fail-closed set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RISC-V has no architectural feature registers, so §5.1 discovery necessarily arrives through the device tree or RHCT and SBI calls rather than the port reading CSRs. Fixing the snapshot encoding in the port keeps every boot-chain parser in agreement and makes a missing mandatory extension fail validation instead of being relabeled optional; IMSIC/APLIC topology stays platform evidence the device composition binds rather than a falsely CPU-local bit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1328, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
