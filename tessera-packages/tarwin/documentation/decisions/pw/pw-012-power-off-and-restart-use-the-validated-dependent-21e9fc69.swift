import DocKit

/// DocKit conversion of `PW-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-012 — Power-off and restart use the validated dependent-before-provider power plane with no wake sources armed.", path: "tarwin/decisions/pw/pw-012-power-off-and-restart-use-the-validated-dependent-21e9fc69")
enum DecisionPW012PowerOffAndRestartUseThe21E9FC69 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Power-off and restart use the validated dependent-before-provider power plane with no wake sources armed. Every device transition must succeed before the platform primitive is invoked once; a device refusal or definite pre-effect platform refusal resumes the suspended prefix in reverse order with cursor recovery, while a platform point-of-no-return result is terminal for the old kernel instance.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.1 names Off and §9.4 gives the Power resource reboot/shutdown authority, but neither specifies device ordering or failure composition for shutdown. Reusing the suspend power plane is the safest ordering because providers remain available while dependents stop, and distinguishing pre-effect refusal from point of no return prevents both repeated platform side effects and resuming a machine that is already going down.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1106, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
