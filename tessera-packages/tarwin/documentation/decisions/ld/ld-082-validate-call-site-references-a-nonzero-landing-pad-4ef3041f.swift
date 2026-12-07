import DocKit

/// DocKit conversion of `LD-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-082 — Validate call-site references: a nonzero landing-pad offset must lie inside the…", path: "tarwin/decisions/ld/ld-082-validate-call-site-references-a-nonzero-landing-pad-4ef3041f")
enum DecisionLD082ValidateCallSiteReferencesANonzero4EF3041F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate call-site references: a nonzero landing-pad offset must lie inside the function extent, and the action field (`first action + 1`) must not exceed the LSDA action count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §14.4 defines landing-pad offsets as positions in the function and the action field as a one-based index into the action table; a pad outside the function or an action index beyond the table has no meaning to the personality routine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1085, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
