import DocKit

/// DocKit conversion of `IM-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-053 — A relative relocation target is inside the kernel image only within the…", path: "tarwin/decisions/im/im-053-a-relative-relocation-target-is-inside-the-kernel-46667c56")
enum DecisionIM053ARelativeRelocationTargetIsInside46667C56 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A relative relocation target is inside the kernel image only within the page-granularity memory extent of a load, or exactly at the image end. The ELF-header page below the first code page and alignment gaps between protection classes are outside even when they lie below the image end; the image-end boundary remains admitted because linker boundary symbols name it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.5 allows relative relocations applied to the running image and IM-002 makes the first page unmapped. A target in that page can never name kernel memory, while rejecting the end boundary would make the image's own boundary symbols unrepresentable. The converter therefore validates the mapped extent rather than the file extent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2297, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
