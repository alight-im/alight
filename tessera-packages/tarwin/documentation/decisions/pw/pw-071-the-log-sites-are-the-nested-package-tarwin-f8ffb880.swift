import DocKit

/// DocKit conversion of `PW-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-071 — The log sites are the nested package tarwin-power/log, which depends on tarwin-power…", path: "tarwin/decisions/pw/pw-071-the-log-sites-are-the-nested-package-tarwin-f8ffb880")
enum DecisionPW071TheLogSitesAreTheNestedF8FFB880 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The log sites are the nested package `tarwin-power/log`, which depends on `tarwin-power` and `tarwin-trace` and so, by TW-024, sits at layer 5; no package of a lower layer may depend on it. `tarwin-power` itself names `tarwin-trace` in test targets only. `log/check-profile.sh` compiles it as allocation-free Embedded Swift for the three targets.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §36.1 puts `tarwin-power` at layer 4 and `tarwin-trace` at layer 5 and forbids a dependency on a higher layer; the kernel log type lives in `tarwin-trace`. The composition that links the kernel image is above every layer and gives the power paths their log.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1855, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
