import DocKit

/// DocKit conversion of `E2E-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "E2E-002 — An implementation-boundary matrix row is revalidated against source-level capability…", path: "tarwin/decisions/e2e/e2e-002-an-implementation-boundary-matrix-row-is-revalidated-0d804b54")
enum DecisionE2E002AnImplementationBoundaryMatrixRowIs0D804B54 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An `implementation-boundary` matrix row is revalidated against source-level capability evidence before it is recorded: the x64 boot-path-kernel boundary holds only while neither tarboot's test-kernel compile selection nor its entry source names x64, and the rv64 UEFI boundary holds only while the platform stand-in's target list has no rv64 entry. When that evidence appears the validator fails the row as `boundary-no-longer-exact`; missing evidence is no verdict.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A boundary recorded once would otherwise become a silent skip when another package gained the missing architecture support. The probes build nothing and do not infer success: they only force the matrix and the scenario implementation to change together, keeping E2E-001's exact-boundary record current without substituting harness code for the owner implementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2863, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
