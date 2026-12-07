import DocKit

/// DocKit conversion of `VM-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-006 — tvmm PCI hot-removal hides the slot from ECAM and BAR decode as soon as removal begins…", path: "tarwin/decisions/vm/vm-006-tvmm-pci-hot-removal-hides-the-slot-from-c66bda03")
enum DecisionVM006TvmmPciHotRemovalHidesTheC66BDA03 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm PCI hot-removal hides the slot from ECAM and BAR decode as soon as removal begins, then quiesces bus mastering, resets the function and releases its backend pins. Cleanup is idempotent and retryable; a failure leaves the function invisible and the slot quarantined, never live again and never reusable, until cleanup completes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires device hot-plug but PCI removal can race guest access and in-flight DMA. Hiding first prevents new guest use; quarantine prevents backing pages or host resources from gaining a second owner when cleanup cannot be proven complete.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1195, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
