import DocKit

/// DocKit conversion of `KC-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-006 — kcore's owning contiguous vector requires an explicit compiler type identity at…", path: "tarwin/decisions/kc/kc-006-kcore-s-owning-contiguous-vector-requires-an-explicit-175b0589")
enum DecisionKC006KcoreSOwningContiguousVectorRequires175B0589 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore's owning contiguous vector requires an explicit compiler type identity at construction and an explicit allocator plus Sleepable/AnyContext selection at every operation that can allocate. It has no dropping deallocation path: `destroy(allocator:)` deinitializes all elements and returns storage, and dropping live ownership is a kernel programming error. Growth is geometric but failure leaves every element and the old allocation untouched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 requires collections that never allocate implicitly but does not define their ownership or growth contract. Kernel allocation context is dynamic caller policy, so storing or inventing one inside the collection would be wrong; explicit destruction is necessary because no allocator object can safely be captured by a noncopyable fixed-layout collection without creating implicit lifetime and type-erasure dependencies.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1465, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
