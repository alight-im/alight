import DocKit

/// DocKit conversion of `LD-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-083 — Validate action-clause references: a positive clause (type index + 1) must not exceed…", path: "tarwin/decisions/ld/ld-083-validate-action-clause-references-a-positive-clause-type-d415c544")
enum DecisionLD083ValidateActionClauseReferencesAPositiveD415C544 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate action-clause references: a positive clause (type index + 1) must not exceed the LSDA type count, and every negative clause's filter index must name a 4-byte filter-table entry inside the `.tirlsda` section, the filter table beginning after the type table.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.4 defines positive clauses as one-based type-table indexes and negative clauses as negated one-based filter indexes; a reference beyond its table names no type and no filter function, so the personality routine could not match it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1086, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
