import DocKit

/// DocKit conversion of `BO-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-007 — Validate x64 kernel-entry control evidence and the actual four-level page tables before…", path: "tarwin/decisions/bo/bo-007-validate-x64-kernel-entry-control-evidence-and-the-9a433c3e")
enum DecisionBO007ValidateX64KernelEntryControlEvidence9A433C3E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate x64 kernel-entry control evidence and the actual four-level page tables before handoff: protected mode and paging are enabled, long mode is active in a 64-bit code segment, LA57 is not selected, interrupts are clear, `rdi` equals the aligned TBIB physical address, and every byte of the caller-established loaded-image extents plus the TBIB page is identity mapped through present 4 KiB, 2 MiB or 1 GiB leaves.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.6 requires 64-bit long mode, paging with an identity map of the loaded images and TBIB, interrupts disabled and the TBIB physical address in `rdi`. Four-level paging is a valid implementation choice even on CPUs that also support LA57. The loaded extents and atomic entry-register evidence cannot be derived from page-table bytes, so they remain caller-established evidence while the walker proves the mapping itself rather than trusting a Boolean.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1014, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
