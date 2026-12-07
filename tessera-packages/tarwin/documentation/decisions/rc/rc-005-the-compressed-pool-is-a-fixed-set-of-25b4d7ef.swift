import DocKit

/// DocKit conversion of `RC-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-005 — The compressed pool is a fixed set of segments under a directory…", path: "tarwin/decisions/rc/rc-005-the-compressed-pool-is-a-fixed-set-of-25b4d7ef")
enum DecisionRC005TheCompressedPoolIsAFixed25B4D7EF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The compressed pool is a fixed set of segments under a directory (`CompressedPoolDirectory`) that owns policy and accounting — where pages store, how full segments are, which segment compaction empties, which segments swap — while tarwin-mm's `CompressedSegment` owns the bytes. The directory never reads segment storage; every operation costs the pool's own records, never a scan of memory. Totals are maintained incrementally from the segments' own reported live bytes so reporting is constant-time and a lost update cannot drift.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        One segment cannot be the pool of section 13.6 because under pressure the pool must hold what the machine's cold anonymous memory is, not what one buffer fits. Neither the spec nor tarwin-mm fixed how many segments exist or how they are chosen; the split keeps byte-level invariants in the segment and machine-level policy in one tested place.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2943, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
