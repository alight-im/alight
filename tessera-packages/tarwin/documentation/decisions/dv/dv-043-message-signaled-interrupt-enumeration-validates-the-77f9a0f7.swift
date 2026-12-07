import DocKit

/// DocKit conversion of `DV-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-043 — Message-signaled interrupt enumeration validates the conventional PCI capability list…", path: "tarwin/decisions/dv/dv-043-message-signaled-interrupt-enumeration-validates-the-77f9a0f7")
enum DecisionDV043MessageSignaledInterruptEnumerationValidatesThe77F9A0F7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Message-signaled interrupt enumeration validates the conventional PCI capability list as a dword-aligned, acyclic chain of at most 64 entries and admits at most one MSI and one MSI-X capability. MSI exact allocations are limited to nonzero powers of two within the capability's decoded 1...32 multiple-message count; MSI-X indices are selected lowest-first from the decoded 1...2,048-entry table as an exact sparse batch, and retirement changes state only after the complete batch is validated. MSI-X table and pending-bit-array placements must lie inside trusted nonzero memory-BAR extents and must not overlap when they share a BAR.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 requires exact atomic MSI/MSI-X vector allocation but does not define capability-list failure policy or index selection. Hardware makes MSI allocations powers of two, while MSI-X has independently indexed entries, so exact allocation necessarily has different validity rules for the two mechanisms. Failing malformed capability geometry closed prevents a device from moving its table outside trusted BAR resources; whole-batch mutation follows DV-015's no-partial-publication rule, and lowest-first selection is deterministic without imposing contiguity hardware does not require.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1151, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
