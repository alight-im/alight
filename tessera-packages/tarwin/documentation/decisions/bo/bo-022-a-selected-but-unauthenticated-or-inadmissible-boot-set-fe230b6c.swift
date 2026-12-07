import DocKit

/// DocKit conversion of `BO-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-022 — A selected but unauthenticated or inadmissible boot set consumes the attempt already…", path: "tarwin/decisions/bo/bo-022-a-selected-but-unauthenticated-or-inadmissible-boot-set-fe230b6c")
enum DecisionBO022ASelectedButUnauthenticatedOrInadmissibleFE230B6C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A selected but unauthenticated or inadmissible boot set consumes the attempt already persisted for its slot. tarboot composes protected selection first because that selection names which object must be read; archive-signature, inventory, rollback and slot-mismatch refusals never restore tries. An explicit recovery request is selected before any counter mutation and leaves both slots byte-for-byte unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.5 requires the decrement before booting an unconfirmed slot but does not define verification failure or recovery interaction. Restoring the counter after a damaged or wrong-path image would let that image occupy the boot path indefinitely without falling back, while consuming the recorded attempt is the same fail-closed outcome as power loss after selection. Recovery is outside A/B selection and must not wear either slot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 284, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
