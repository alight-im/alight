import DocKit

/// DocKit conversion of `LD-140` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-140 — Section 7.2 step 3 has the kernel lay out static TLS \"(TVISA.md section 19.2)\", and…", path: "tarwin/decisions/ld/ld-140-section-7-2-step-3-has-the-kernel-a74cc2b1")
enum DecisionLD140Section72Step3HasA74CC2B1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 7.2 step 3 has the kernel lay out static TLS "(TVISA.md section 19.2)", and TVISA.md sections 19.1 and 19.3 say LibTessera creates threads with their control blocks and TLS areas. A new process's main thread exists before any LibTessera code has run, and section 11.2 enters it with a thread pointer, so that one thread's area is made by the kernel. `ProcessMainThreadArea.make` (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/MainThreadArea.swift`) builds it: one anonymous object sized from the process's `StaticTLSLayout` after every initial image is reserved and the 64 KiB surplus is reserved (a layout without the surplus is refused, since a later image could then never be given a block); the 64-byte control block at an address with the layout's thread-pointer alignment, blocks above it on aarch64 and rv64 and below it on x64, at the offsets the images' code was bound with. Each image's block is filled from the template as the process holds it after the loader's writes (read from the process's own copy of the image's data), so a relocated or signed word in a template is this process's value, not the file's; bytes past the template's file-backed part and the surplus are zero. The kernel writes the control block's first field, its own address, and leaves the rest zero: the stack protector value, stack limit, runtime state and shadow-stack base are LibTessera's and the thread-creation path's to set before code that reads them runs. The area is mapped read-write, never executable, with one inaccessible page on each side, at a base the caller draws (page- and thread-pointer-aligned). Blocks are checked before anything is made: in load order, each farther from the control block than the one before and inside the layout, its template inside data pages the plan marks present and not executable and that the loader has written. Any refusal leaves no object and no mapping. `discard` unmaps the area, revokes its translations and destroys the object. Later threads' areas stay LibTessera's (`libtessera/Sources/LibTesseraNative/ThreadCreation.swift` computes the same layout), and copying a later image's template into existing threads' surplus is not part of this piece.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The area costs its own pages: one object, one mapping and a copy of the templates, whatever the number of processes or areas that exist (benchmark `testMakingAMainThreadAreaCostDoesNotGrowWithTheAreasThatExist`). Reading the process's written copy avoids rerunning relocations per thread.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocMarkdown(#"""
        Section 7.2 step 3 and TVISA.md section 19 fix the layout and who creates threads; neither says who builds the first thread's area or from which bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2636, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
