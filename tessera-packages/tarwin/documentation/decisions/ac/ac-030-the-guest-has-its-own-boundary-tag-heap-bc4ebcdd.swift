import DocKit

/// DocKit conversion of `AC-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-030 — The guest has its own boundary-tag heap behind posix_memalign/free, serialized by a…", path: "tarwin/decisions/ac/ac-030-the-guest-has-its-own-boundary-tag-heap-bc4ebcdd")
enum DecisionAC030TheGuestHasItsOwnBoundaryBC4EBCDD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest has its own boundary-tag heap behind `posix_memalign`/`free`, serialized by a KCore spin lock, and its C memory routines are byte loops compiled with loop-idiom recognition off. Kernel modules are still compiled with allocation disabled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Embedded Swift needs an allocator for the harness's closures and buffers, and concurrent actors allocate. Loop-idiom recognition turns `memset` into a call to itself. Using the kernel allocator would make the harness depend on a subsystem under test.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2234, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
