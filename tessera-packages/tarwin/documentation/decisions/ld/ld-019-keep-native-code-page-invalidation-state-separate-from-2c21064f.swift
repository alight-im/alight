import DocKit

/// DocKit conversion of `LD-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-019 — Keep native code-page invalidation state separate from the rebuildable proof cache.", path: "tarwin/decisions/ld/ld-019-keep-native-code-page-invalidation-state-separate-from-2c21064f")
enum DecisionLD019KeepNativeCodePageInvalidationState2C21064F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keep native code-page invalidation state separate from the rebuildable proof cache. Any failed exact-page preparation invalidates that image instance permanently; report termination once and treat later attempts as already invalid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3/SE-002 permits no retry after a bad code page. The pager cannot use a malformed proof or inconsistent fault input as a safe execution state, and cache rebuilding must never erase the security outcome.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 542, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
