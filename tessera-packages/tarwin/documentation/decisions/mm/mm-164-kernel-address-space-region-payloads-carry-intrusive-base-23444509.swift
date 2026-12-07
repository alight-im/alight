import DocKit

/// DocKit conversion of `MM-164` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-164 — Kernel-address-space region payloads carry intrusive base-address AVL links and…", path: "tarwin/decisions/mm/mm-164-kernel-address-space-region-payloads-carry-intrusive-base-23444509")
enum DecisionMM164KernelAddressSpaceRegionPayloadsCarry23444509 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-address-space region payloads carry intrusive base-address AVL links and free-list links, with roots and probe evidence in caller-owned `KernelAddressLayoutIndex` storage. Installation proves overlap through the single predecessor that can intersect a disjoint sorted interval set, permission lookup follows one AVL path, and boot-time page-table sealing walks active tree nodes rather than provisioned empty capacity, while later page-table writability queries use the maintained writable-region count in constant time. The layout has no removal operation because kernel regions are boot-installed for the lifetime of the kernel address space.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.14 requires separately randomized kernel regions, a non-executable direct map, no writable executable kernel memory and read-only code page tables after boot. It does not specify the boot layout data structure. Kernel permission checks can be frequent and the table may be provisioned for platform-specific regions, so Tarwin's scale rule requires exact indexing rather than scanning fixed capacity even though ordinary machines install few regions. Removal is deliberately absent because §13.14 defines no kernel-region unmap operation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1253, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
