import DocKit

/// DocKit conversion of `LD-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-093 — Add the knownRuntimeIdentifier predicate for the TVISA 26.11.1 runtime-entry identifier…", path: "tarwin/decisions/ld/ld-093-add-the-knownruntimeidentifier-predicate-for-the-tvisa-26-5093e90e")
enum DecisionLD093AddTheKnownruntimeidentifierPredicateForThe5093E90E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Add the knownRuntimeIdentifier predicate for the TVISA 26.11.1 runtime-entry identifier set and use it in the arm64 runtime-binding admission.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Runtime-entry identifiers are a closed spec-defined set; admitting others accepts images the runtime cannot bind.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1224, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
