import DocKit

/// DocKit conversion of `ST-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-062 — TrfsFilePager's indexes live in the page and lease records the kernel pins, so the…", path: "tarwin/decisions/st/st-062-trfsfilepager-s-indexes-live-in-the-page-and-35491201")
enum DecisionST062TrfsfilepagerSIndexesLiveInThe35491201 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TrfsFilePager`'s indexes live in the page and lease records the kernel pins, so the cache needs no other storage: pages are found through chains keyed by (object, offset), clean pages nobody holds form one list in order of last release and the oldest is the one a miss evicts, and the pages that are dirty or have a writer are kept in a ring per object, reached through one leader per object, so `flush(object:)` visits only that object's dirty pages. A lease token carries its slot, so a release finds its record directly, and a token is never issued twice. A dirty page is never evicted: it leaves by a successful writeback or by `abandon(object:)`, which the owner of a file version that can no longer be written back calls so those pages stop holding slots; `abandon` leaves a page that still has a lease.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.3 makes the file cache the machine's file memory, so its cost must not depend on how many pages are cached; the spec names no eviction order or index, and a slab-only layout keeps the pager free of allocation in the kernel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2533, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
