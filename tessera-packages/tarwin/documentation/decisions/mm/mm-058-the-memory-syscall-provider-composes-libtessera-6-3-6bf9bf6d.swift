import DocKit

/// DocKit conversion of `MM-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-058 — The memory syscall provider composes LibTessera §6.3 as a synchronous CallProvider over…", path: "tarwin/decisions/mm/mm-058-the-memory-syscall-provider-composes-libtessera-6-3-6bf9bf6d")
enum DecisionMM058TheMemorySyscallProviderComposesLibtessera6BF9BF6D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory syscall provider composes LibTessera §6.3 as a synchronous CallProvider over a class-owned MemoryComposition (object space plus fixed-capacity koid binding table with per-object mapping counts), with rights checked through the caller's handle epoch and all user memory copied fault-recoverably. Resize and cache-policy changes are Busy while any mapping exists, Write|Execute is unconditionally NotEntitled because neither the entitlement nor a writable-executable leaf encoding exists, contiguous creation is Unsupported until the contiguous-reserve composition supplies physical bases, and ranged slices are Unsupported until the object entries carry offset windows.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Mapping-count gating implements the spec's before-first-mapping and Busy rules without mechanism-visible global state; the honest Unsupported answers prevent silent semantic substitution, because a whole-object clone is not a windowed slice and a non-contiguous object is not a contiguous one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 649, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
