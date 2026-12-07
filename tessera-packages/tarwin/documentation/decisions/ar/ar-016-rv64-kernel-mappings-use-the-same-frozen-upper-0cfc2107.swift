import DocKit

/// DocKit conversion of `AR-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-016 — rv64 kernel mappings use the same frozen upper-half template construction as x64…", path: "tarwin/decisions/ar/ar-016-rv64-kernel-mappings-use-the-same-frozen-upper-0cfc2107")
enum DecisionAR016Rv64KernelMappingsUseTheSame0CFC2107 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 kernel mappings use the same frozen upper-half template construction as x64: entries 256...511 of each process root name shared lower-level kernel tables. Kernel leaves clear User, enforce W^X, set A and set D when writable because kernel mappings are published complete rather than demand-accounted; device leaves use PBMT=IO and are never global. The stvec kernel-address boundary is the selected Sv48/Sv57 canonical upper half, not the lower Sv39 boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        rv64 has one SATP root per active address space, so the same structural sharing problem exists even though ASIDs avoid flushes. RISC-V table pointers have the same encoding on user and kernel paths, making the leaf User bit the architecture boundary; template freezing supplies the cross-process consistency evidence instead. A/D initialization avoids inventing demand-fault accounting for permanently resident kernel memory. Sv48 and Sv57 have different canonical boundaries, and using Sv39's boundary would reject valid Tarwin kernel addresses or misclassify the layout the specification mandates.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1339, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
