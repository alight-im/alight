import DocKit

/// DocKit conversion of `IM-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-021 — The panic record region is the first memory-map extent of type panic record (Appendix…", path: "tarwin/decisions/im/im-021-the-panic-record-region-is-the-first-memory-d8a70a4a")
enum DecisionIM021ThePanicRecordRegionIsTheD8A70A4A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic record region is the first memory-map extent of type `panic record` (Appendix A.1), used through the direct map up to 1 MiB. A map without one gives a panic that resets without a record. At boot the kernel validates the region with `tarwin-trace`'s `panicRecordCause` and publishes the cause of a committed record in its boot record page; it does not consult TBIB offset 208, which it treats as the boot chain's statement for user-space collection, and it leaves the record in place until a panic of its own replaces it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 requires a reserved RAM region preserved across warm reset and Appendix A.1 gives the map a type for it; nothing says how the kernel finds its own region. The map is the one place the boot chain already describes memory the allocator must not take.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Using the address at TBIB offset 208 as the region (rejected: it is defined as the previous kernel's record, and is 0 on a first boot, when a region is still needed).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2264, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
