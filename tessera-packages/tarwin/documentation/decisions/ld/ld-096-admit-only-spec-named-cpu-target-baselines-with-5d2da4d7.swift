import DocKit

/// DocKit conversion of `LD-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-096 — Admit only spec-named CPU target baselines with their exact scale byte and feature…", path: "tarwin/decisions/ld/ld-096-admit-only-spec-named-cpu-target-baselines-with-5d2da4d7")
enum DecisionLD096AdmitOnlySpecNamedCpuTarget5D2DA4D7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Admit only spec-named CPU target baselines with their exact scale byte and feature closure in unsigned-artifact target validation: aarch64.base/v86/v9, x64.v3/v4/avx10_2/apx, rv64.base/zvk, with W0-baseline matching for unmodified baselines.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The previous check validated only the feature closure, admitting arbitrary target names the ISA spec never defines.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1227, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
