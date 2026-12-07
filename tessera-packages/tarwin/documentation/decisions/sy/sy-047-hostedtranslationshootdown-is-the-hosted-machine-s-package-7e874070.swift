import DocKit

/// DocKit conversion of `SY-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-047 — HostedTranslationShootdown is the hosted machine's package boundary between…", path: "tarwin/decisions/sy/sy-047-hostedtranslationshootdown-is-the-hosted-machine-s-package-7e874070")
enum DecisionSY047HostedtranslationshootdownIsTheHostedMachineS7E874070 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedTranslationShootdown` is the hosted machine's package boundary between `TranslationShootdown` and the hosted translation hardware. The binding pins one CPU mailbox table and captured-target scratch for the machine, supplies broadcast invalidation where the unit has it, local invalidation on the initiating CPU and remote-call inter-processor delivery otherwise, and has each target serve only its own exact mailbox ticket before acknowledging. Range and whole-identifier invalidations must run on their declared initiating CPU and validate their architectural input before reserving a generation; completion and abandonment remain the coordinator's captured-target evidence operations rather than machine-width scans.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SY-036 through SY-046 made shootdown ordering exact but left every hosted composition to wire architecture invalidation, IPI delivery and target service by hand. A composition that acknowledged before local invalidation, sent a remote call without serving the exact ticket or treated delivery as completion could make reused backing visible through a stale per-CPU translation cache. The hosted binding makes the correct ordering structural while retaining the coordinator's scale rule: explicit target lists are copied once, polling visits only captured targets and offline or refusing remote delivery fails closed instead of being mistaken for evidence. Tests: `HostedTranslationShootdownTests` non-broadcast remote cache invalidation before completion, broadcast synchronous completion evidence, malformed-input rejection before generation reservation, offline-target fail-closed recovery, mismatched-machine rejection, and masked-target abandonment followed by exact repair completion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 110, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
