import DocKit

/// DocKit conversion of `BO-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-002 — Persist slot choice and attempt decrement before boot.", path: "tarwin/decisions/bo/bo-002-persist-slot-choice-and-attempt-decrement-before-boot-acaa54ae")
enum DecisionBO002PersistSlotChoiceAndAttemptDecrementACAA54AE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Persist slot choice and attempt decrement before boot. Use recovery on exhausted attempts or malformed protected state; never advance the security floor from an unconfirmed candidate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Preserve rollback and recovery semantics across power loss.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 268, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
