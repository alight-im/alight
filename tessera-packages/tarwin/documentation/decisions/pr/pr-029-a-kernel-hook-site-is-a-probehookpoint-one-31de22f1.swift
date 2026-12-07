import DocKit

/// DocKit conversion of `PR-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-029 — A kernel hook site is a ProbeHookPoint: one fixed identifier and hook family, at most one attached image.", path: "tarwin/decisions/pr/pr-029-a-kernel-hook-site-is-a-probehookpoint-one-31de22f1")
enum DecisionPR029AKernelHookSiteIsA31DE22F1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A kernel hook site is a `ProbeHookPoint`: one fixed identifier and hook family, at most one attached image. A hit loads the published image once; zero means return, without building the context. Otherwise the hit registers on one of eight cache-line-separated in-flight counters chosen by its CPU, re-reads the published image, and only then enters it. Detach clears the published image, then succeeds only when every counter reads zero; until then the point stays owned and refuses a new image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 rule 3 requires detach to unpublish, wait for in-flight executions to drain, and only then unpin. Register-then-recheck against clear-then-scan means a hit either sees the cleared image or is seen by the scan, so no hit can enter an image whose pins are gone. The unarmed path is one load and one compare, and separate counters keep hits on different CPUs off one cache line inside the 50 ns budget.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 360, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
