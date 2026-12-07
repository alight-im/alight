import DocKit

/// DocKit conversion of `MM-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-028 — Reclamation is one composed reclaimStep: purge, then compression, then swap where the…", path: "tarwin/decisions/mm/mm-028-reclamation-is-one-composed-reclaimstep-purge-then-715d8811")
enum DecisionMM028ReclamationIsOneComposedReclaimstepPurge715D8811 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reclamation is one composed `reclaimStep`: purge, then compression, then swap where the device class allows, with a failed mechanism falling through to the next and `exhausted` as the exact jetsam precondition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.10.3 fixes the mechanism order; leaving the composition to integrators would let pressure handling skip ahead or escalate to jetsam while compression or swap could still reclaim.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 619, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
