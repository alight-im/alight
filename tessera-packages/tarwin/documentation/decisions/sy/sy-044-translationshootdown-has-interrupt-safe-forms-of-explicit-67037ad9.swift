import DocKit

/// DocKit conversion of `SY-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-044 — TranslationShootdown has interrupt-safe forms of explicit and predicate target capture…", path: "tarwin/decisions/sy/sy-044-translationshootdown-has-interrupt-safe-forms-of-explicit-67037ad9")
enum DecisionSY044TranslationshootdownHasInterruptSafeFormsOf67037AD9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TranslationShootdown` has interrupt-safe forms of explicit and predicate target capture plus completion polling. Each form masks only while the coordinator's scratch gate is owned: the explicit target copy, each predicate capture write and the captured-target completion scan. The exact caller token is restored after the gate is released. Architecture broadcast/local invalidation, IPI delivery, residency predicates and final atomic ticket transitions remain outside the mask.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Translation invalidation runs on memory-management, interrupt and machine-reset paths where the shootdown scratch gate can be shared by an interrupted lower-priority context on the same CPU. The unmasked forms had no correct caller-side discipline for that sharing, reproducing the same-CPU spin deadlock shape closed by SY-037 through SY-042. The coordinator's gate protects only captured-target scratch coherence, so masking the complete architecture operation or the residency predicate would add unbounded interrupt latency and lock-order inversion without protecting additional shootdown state. Tests: `TranslationShootdownTests` interrupt explicit-target and predicate ordering cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 161, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
