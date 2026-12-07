import DocKit

/// DocKit conversion of `AR-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-013 — rv64 leaf invalidation selects SINVAL.VMA when Svinval is present and uses SFENCE.VMA…", path: "tarwin/decisions/ar/ar-013-rv64-leaf-invalidation-selects-sinval-vma-when-svinval-362ceefa")
enum DecisionAR013Rv64LeafInvalidationSelectsSinvalVma362CEEFA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 leaf invalidation selects SINVAL.VMA when Svinval is present and uses SFENCE.VMA only for whole-address-space/whole-ASID invalidation or as a diagnostic fallback on hardware feature validation would already reject.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §18.3 names Svinval, but SINVAL.VMA architecturally invalidates leaf translations rather than every cached walk level. Using it for exact leaf evidence and retaining SFENCE.VMA for broader scopes is the narrow correct split; omitting SINVAL entirely failed the architecture-specific rule, while using it for whole-context invalidation would be incomplete.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1331, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
