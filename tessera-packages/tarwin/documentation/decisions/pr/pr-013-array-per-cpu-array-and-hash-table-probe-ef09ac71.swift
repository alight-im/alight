import DocKit

/// DocKit conversion of `PR-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-013 — Array, per-CPU-array and hash-table probe-map backing objects are noncopyable fixed-storage owners.", path: "tarwin/decisions/pr/pr-013-array-per-cpu-array-and-hash-table-probe-ef09ac71")
enum DecisionPR013ArrayPerCpuArrayAndHashEF09AC71 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Array, per-CPU-array and hash-table probe-map backing objects are noncopyable fixed-storage owners. Construction requires the exact pinned byte extent for the declared shape, zeroes it before exposure, and all probe access is a whole-bounds-checked copy through the helper API; a failed access performs no input or output callback.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 requires fixed-capacity probe maps and no heap, but does not define how kernel backing storage is exposed to verified probes. Exact noncopyable backing ownership prevents shape/extent mismatches, stale reused bytes and duplicate owners, while validating the complete access before any callback keeps malformed probe input from becoming a partial mutation or observable side effect.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 344, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
