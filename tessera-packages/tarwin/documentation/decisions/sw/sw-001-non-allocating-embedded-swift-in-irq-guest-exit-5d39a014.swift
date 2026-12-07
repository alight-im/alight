import DocKit

/// DocKit conversion of `SW-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SW-001 — Non-allocating Embedded Swift in IRQ, guest-exit, probe-hit and panic paths; Embedded…", path: "tarwin/decisions/sw/sw-001-non-allocating-embedded-swift-in-irq-guest-exit-5d39a014")
enum DecisionSW001NonAllocatingEmbeddedSwiftInIrq5D39A014 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Non-allocating Embedded Swift in IRQ, guest-exit, probe-hit and panic paths; Embedded Swift for the kernel; regular Swift for tvmm, compiler analysis, exporter, controller and tests.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        No Foundation or hosted runtime in a kernel target. Host build and freestanding code generation are distinct checks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 266, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
