import DocKit

/// DocKit conversion of `SE-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-008 — Treat heap type isolation, allocation zero-initialization and stack protection as…", path: "tarwin/decisions/se/se-008-treat-heap-type-isolation-allocation-zero-initialization-f04938af")
enum DecisionSE008TreatHeapTypeIsolationAllocationZeroF04938AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Treat heap type isolation, allocation zero-initialization and stack protection as required hardening outcomes on every architecture; require heap quarantine on x64 and rv64, while AArch64 requires MTE only when the hardware is present and may use quarantine as an additional mechanism.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2 makes these heap and stack properties mandatory but does not name portable outcome bits. The table expressly includes quarantine for x64 and rv64 and makes AArch64 MTE conditional on hardware presence, so the minimum required outcome set follows that architecture-specific wording without making optional hardware mandatory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 506, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
