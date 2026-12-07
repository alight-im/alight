import DocKit

/// DocKit conversion of `IM-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-045 — Kernel-thread shadow storage is mapped through the architecture's supervisor…", path: "tarwin/decisions/im/im-045-kernel-thread-shadow-storage-is-mapped-through-the-649497af")
enum DecisionIM045KernelThreadShadowStorageIsMapped649497AF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel-thread shadow storage is mapped through the architecture's supervisor shadow-stack leaf encoding where one is mandatory: rv64 uses the Zicfiss write-only leaf and x64 uses CET's Write=0/Dirty=1 leaf. Backing frames are zeroed through the direct map before the leaf exists and are not used through that alias afterward. aarch64 shadow storage remains ordinary kernel data until FEAT_GCS is proven machine-wide and the architecture's guarded permission layout is selected, because GCS is optional evidence and the leaf encoding is a machine-wide translation-format choice.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.3 requires a supervisor shadow stack beside every kernel thread stack, but does not say how the composition creates memory that admits only shadow-stack instructions. Encoding the leaf at mapping time makes the memory correct before a thread context can use it; initializing through a shadow instruction or WRSS is then architecture work rather than an ordinary-store exception. Keeping aarch64 ordinary until the machine-wide GCS decision avoids mixing a guarded permission layout with evidence that may differ between processors.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2288, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
