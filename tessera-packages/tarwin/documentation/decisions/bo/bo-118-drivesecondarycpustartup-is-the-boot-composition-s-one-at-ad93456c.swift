import DocKit

/// DocKit conversion of `BO-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-118 — driveSecondaryCPUStartup is the boot composition's one-at-a-time secondary-processor startup drive.", path: "tarwin/decisions/bo/bo-118-drivesecondarycpustartup-is-the-boot-composition-s-one-at-ad93456c")
enum DecisionBO118DrivesecondarycpustartupIsTheBootCompositionSAD93456C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `driveSecondaryCPUStartup` is the boot composition's one-at-a-time secondary-processor startup drive. It takes requests only from the startup controller's immutable inventory order, invokes the architecture transaction once per processor, and starts the ten-second online budget when that transaction accepts. The boot-side evidence readers never mutate startup state; the drive itself admits security evidence and then kernel-entry evidence through the controller's one-shot transitions. Entry evidence visible before security evidence is an immediate ordering violation, a missing or wrong security report is terminal transition evidence, and security or entry absence at the budget deadline is exact timeout evidence with the probe count. An architecture issue failure is wrapped with the immutable inventory identity and is never retried, whether it occurred before or after a machine-visible doorbell, because a second start could online the same processor twice. Processors are started strictly one at a time so failure evidence names exactly one machine transition, and the successful report counts entered secondaries and total evidence probes while never counting the already running boot processor.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 makes secondary-processor publication security-first and exact, while an architectural startup transaction can become machine-visible before its result is known. A retry could start the same processor twice, parallel starts would make terminal evidence ambiguous, and mutable evidence readers could hide substitution or ordering violations; one-at-a-time immutable-order composition keeps every refusal attributable to exactly one machine transition. Tests: `SecondaryCPUStartupDriveTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 199, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
