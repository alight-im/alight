import DocKit

/// DocKit conversion of `DG-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DG-001 — TarwinDiagnostic is the single semantic catalogue for every §35 code; each value…", path: "tarwin/decisions/dg/dg-001-tarwindiagnostic-is-the-single-semantic-catalogue-for-50fcbb3b")
enum DecisionDG001TarwindiagnosticIsTheSingleSemanticCatalogue50FCBB3B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinDiagnostic` is the single semantic catalogue for every §35 code; each value carries its exact area/number, owning kernel-log category and mandated response, and ASCII is emitted only at serialization.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A stringly typed label can drift from the refusal, termination, restart or panic it is meant to evidence. One catalogue makes every diagnostic testable and keeps panic paths non-allocating.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 479, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
