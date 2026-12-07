import DocKit

/// DocKit conversion of `MM-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-049 — Every successful cache-policy mutation increments a per-object monotonic generation…", path: "tarwin/decisions/mm/mm-049-every-successful-cache-policy-mutation-increments-a-per-7e1a831f")
enum DecisionMM049EverySuccessfulCachePolicyMutationIncrements7E1A831F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every successful cache-policy mutation increments a per-object monotonic generation exposed to the architecture layer. Clones start a fresh generation; failed or sealed mutations never bump it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MM-038 leaves invalidation of already-published translations to the architecture layer, but a silent mutation gives that layer no evidence anything changed. Mismatched caching attributes are architecturally unpredictable, so exact-once invalidation needs monotonic change evidence at the object boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 640, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
