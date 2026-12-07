import DocKit

/// DocKit conversion of `GP-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-038 — Output protection levels are nonzero ordered family-neutral integers per connector; any…", path: "tarwin/decisions/gp/gp-038-output-protection-levels-are-nonzero-ordered-family-11107dd1")
enum DecisionGP038OutputProtectionLevelsAreNonzeroOrdered11107DD1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Output protection levels are nonzero ordered family-neutral integers per connector; any report weaker than the previous one advances a per-connector protection generation, and a protected presentation proof is valid only for the generation it was admitted under, even after the link renegotiates the same level. Link changes are read once and fold; a downgrade among folded changes is kept.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 24 requires downgrade to fail or blank protected presentation and to be reported, but does not say what happens to a frame admitted before a downgrade that is latched after a renegotiation. Failing it is the only answer that never shows content over a negotiation that was not the one checked.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2350, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
