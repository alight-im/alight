import DocKit

/// DocKit conversion of `BO-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-042 — Protected slot state, its revision-1 byte encoding, TPM NV transport…", path: "tarwin/decisions/bo/bo-042-protected-slot-state-its-revision-1-byte-encoding-d996e4d1")
enum DecisionBO042ProtectedSlotStateItsRevision1D996E4D1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Protected slot state, its revision-1 byte encoding, TPM NV transport, selection/confirmation/update transitions and confirmed-floor advancement are runtime boot-state primitives in `tarwin-boot`; `tarboot` re-exports them for selection but owns only firmware discovery and object loading. Runtime confirmation is only the persistent success transition for the exact booted active slot. The anti-rollback floor remains tarboot's later-boot duty after it has selected and authenticated the same confirmed slot's boot set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.5 assigns distinct actors: `tessera.init` sets the success flag after services start, while `tarboot` raises the monotonic counter after a confirmed boot. Keeping the primitives only in the separate boot-loader package either makes them unreachable to the runtime init path or invites a second implementation; sharing them does not move the counter transition into init.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 293, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
