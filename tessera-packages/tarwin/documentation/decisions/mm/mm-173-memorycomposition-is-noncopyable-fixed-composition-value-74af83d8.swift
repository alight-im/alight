import DocKit

/// DocKit conversion of `MM-173` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-173 — MemoryComposition is noncopyable fixed-composition value state rather than a class.", path: "tarwin/decisions/mm/mm-173-memorycomposition-is-noncopyable-fixed-composition-value-74af83d8")
enum DecisionMM173MemorycompositionIsNoncopyableFixedCompositionValue74AF83D8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        MemoryComposition is noncopyable fixed-composition value state rather than a class. Call contexts expose it through a settable class-bound property, implemented with `_read`/`_modify` where the composition lives in pinned storage, so every operation mutates the one serialized instance in place.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13 makes memory composition kernel-owned fixed state and §8.2 forbids implicit allocation. A class instance is itself an allocation in the Embedded kernel profile, while copying binding/object ownership would duplicate authority. Noncopyable placement preserves identity without requiring the syscall-context implementation itself to become value state in this package boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1534, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
