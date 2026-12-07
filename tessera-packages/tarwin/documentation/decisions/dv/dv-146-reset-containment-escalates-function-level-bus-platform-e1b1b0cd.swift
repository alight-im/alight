import DocKit

/// DocKit conversion of `DV-146` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-146 — Reset containment escalates function-level → bus → platform only after a definite…", path: "tarwin/decisions/dv/dv-146-reset-containment-escalates-function-level-bus-platform-e1b1b0cd")
enum DecisionDV146ResetContainmentEscalatesFunctionLevelBusE1B1B0CD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Reset containment escalates function-level → bus → platform only after a definite failure of the current mechanism. An uncertain reset answer retries the same mechanism because the device may already be inside that reset; a device with no available reset mechanism cannot be offered for transparent restart.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.6 requires function-level reset where available, otherwise bus or platform reset, but does not define escalation or uncertainty. Retrying an uncertain operation is the idempotent interpretation of a lost answer, while escalating past it could put the device through two overlapping resets. Refusing transparent restart with no reset mechanism follows section 1.3's no-compromise rule rather than silently weakening failure containment.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3042, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
