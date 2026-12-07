import DocKit

/// DocKit conversion of `BO-119` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-119 — EarlyBootComposition.driveSecondaryStartup is the composition's machine-reaching…", path: "tarwin/decisions/bo/bo-119-earlybootcomposition-drivesecondarystartup-is-the-9093655e")
enum DecisionBO119EarlybootcompositionDrivesecondarystartupIsThe9093655E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EarlyBootComposition.driveSecondaryStartup` is the composition's machine-reaching secondary-startup transition. The startup controller is validated against the composition's admitted firmware inventory before the first machine-visible doorbell — the same family, population, immutable-identity and x64 mailbox-binding validation publication performs, factored into one comparison both phases share — so a substituted or wrong-population controller and an unadmitted mailbox transport are exact refusal evidence that never reaches the machine. Starting processors is part of the publication path, so the memory inventory must be established first: a kernel-entered secondary runs in a machine whose inventory already exists. The composition's one drive attempt is consumed before the first doorbell and never repeated, whether the drive completes or fails, because an architecture transaction failure does not prove its doorbell never started the processor; a second attempt is exact `secondaryStartupAlreadyDriven` evidence. Drive failures are the unchanged `SecondaryCPUStartupDriveFailure` evidence carrying the architecture transaction's own failure, wrapped rather than renumbered. The completed report becomes public composition evidence. Publication is deliberately not gated on the report: publication's authority is the startup controller's own one-shot all-or-nothing state, which no drive can forge, and gating would make the controller's exact publication refusals unreachable behind composition-state evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 makes secondary-processor startup exact publication evidence, while a startup transaction can become machine-visible before its result is known. Validating controller, inventory and transport before the first doorbell keeps substituted evidence off the machine, requiring memory inventory first means entered secondaries run in a machine whose inventory exists, and consuming the one drive attempt prevents a second start of the same processor. Publication stays controlled by the startup controller's one-shot authority rather than being renumbered behind drive state. Tests: `EarlyBootCompositionTests` composition-drive cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 194, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
