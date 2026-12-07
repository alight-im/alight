import DocKit

/// DocKit conversion of `AX-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-014 — x64 kernel mappings are built as a frozen upper-half template whose top-level entries…", path: "tarwin/decisions/ax/ax-014-x64-kernel-mappings-are-built-as-a-frozen-114e9cc9")
enum DecisionAX014X64KernelMappingsAreBuiltAs114E9CC9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 kernel mappings are built as a frozen upper-half template whose top-level entries 256...511 are copied once into each process root; the referenced lower-level kernel tables remain shared, pinned and immutable. Kernel table links use Present/RW with User clear, while user-table links use Present/RW/User. Template insertion is kernel-only, W^X, non-replacing and rejects any leaf extent overlapping the table backing. Global is an explicit caller choice only for translations identical on every CPU, never per-CPU or device windows.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.1 gives x64 one upper kernel half but x64 has a single CR3 rather than separate user/kernel roots. Copying the frozen top-level spine is the architecture's standard shared-kernel-half construction; indices 256...511 are exactly the canonical upper half in both four- and five-level paging, so no user index is shared. Freezing before import is the smallest enforceable evidence that every process observes the same kernel generation. Self-table leaves are rejected because a writable or executable alias of protected page-table memory would violate section 25.2's gated-writer boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1338, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
