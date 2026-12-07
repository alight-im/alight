import DocKit

/// DocKit conversion of `OB-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-010 — A PerformanceSession object is noncopyable and permanently records its scope, target and creating owner.", path: "tarwin/decisions/ob/ob-010-a-performancesession-object-is-noncopyable-and-permanently-819aaf3b")
enum DecisionOB010APerformancesessionObjectIsNoncopyableAnd819AAF3B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A `PerformanceSession` object is noncopyable and permanently records its scope, target and creating owner. Every start, read, stop and close requires that same owner; object close disables and releases active hardware exactly once while folding the final count into the saturating total before sealing the object.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 names `PerformanceSession` objects and their creation authority but does not state ownership after handle transfer or destruction ordering. Noncopyability preserves single object ownership in the kernel composition; retaining the owner prevents a transferred handle from becoming a confused deputy, and making close the release boundary prevents leaked or double-released PMU hardware state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 400, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
