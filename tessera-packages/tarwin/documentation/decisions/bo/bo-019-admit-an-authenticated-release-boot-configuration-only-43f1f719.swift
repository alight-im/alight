import DocKit

/// DocKit conversion of `BO-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-019 — Admit an authenticated release boot configuration only when its slot exactly names the…", path: "tarwin/decisions/bo/bo-019-admit-an-authenticated-release-boot-configuration-only-43f1f719")
enum DecisionBO019AdmitAnAuthenticatedReleaseBootConfiguration43F1F719 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Admit an authenticated release boot configuration only when its slot exactly names the protected selection: the selected normal A/B slot or recovery. Equality with the monotonic security floor is admissible, every lower version is rollback, and a missing floor or uncertain protected selection admits no boot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§6.3 and 6.5 put a slot and security version in the boot set but do not define their composition with protected slot selection. Exact equality prevents bytes signed for one boot path from authorizing another, while fail-closed treatment of absent floor or persistence evidence preserves anti-rollback authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 281, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
