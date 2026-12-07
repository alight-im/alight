import DocKit

/// DocKit conversion of `SE-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-078 — Non-keyed hosted protected data has the same optional page-table region as keyed protected data.", path: "tarwin/decisions/se/se-078-non-keyed-hosted-protected-data-has-the-same-aebf8694")
enum DecisionSE078NonKeyedHostedProtectedDataHasAEBF8694 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Non-keyed hosted protected data has the same optional page-table region as keyed protected data. `HostedProtectedData` sizes its allocation and `KernelProtectedData` composition from the caller's `pageTablePageCount`, exposes the region as `pageTablePages`, and leaves entry validation, whole-page clearing, per-CPU alias use and exact failure behavior in `KernelProtectedData`; zero remains the default so existing record-only compositions allocate no translation-table words.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2.1 puts protected translation tables after the protected records, but the alias-protected hosted composition exposed only the three record tables while the keyed composition already carried the page-table region. Duplicating page-table validation in the hosted layer would fork the W^X and failure contract, so hosted composition parity forwards capacity and exposes the existing gate unchanged. Tests: `ProtectedDataTests.testAliasCompositionProtectsWholeTranslationTablePages`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 213, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
