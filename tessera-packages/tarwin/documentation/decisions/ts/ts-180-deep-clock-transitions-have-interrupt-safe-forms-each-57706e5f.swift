import DocKit

/// DocKit conversion of `TS-180` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-180 — Deep clock transitions have interrupt-safe forms.", path: "tarwin/decisions/ts/ts-180-deep-clock-transitions-have-interrupt-safe-forms-each-57706e5f")
enum DecisionTS180DeepClockTransitionsHaveInterruptSafe57706E5F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deep clock transitions have interrupt-safe forms. Each `*Interrupts` form masks before the first counter or comparator-hardware access, keeps the mask across clock publication, lane publication refresh, comparator disarm or programming, and restores the exact caller token exactly once after the whole transition, including rejection. This covers direct lane refresh, UTC step, slew and leap-smear transitions, suspend and resume; the unmasked forms remain for callers already holding outer interrupt exclusion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A clock transition is itself a timer-lane mutation because it republishes deadline evidence and reprograms the owning CPU's comparator. Without a package-boundary masked form, a comparator interrupt on that CPU could drain, republish and reprogram the lane between the time-page publication and the transition's own lane repair, after which the transition would resume with stale center and comparator state. Suspend and resume have the same race around comparator disarm and counter-epoch replacement. Masking is the complete same-CPU exclusion for the per-CPU lane; remote CPUs still require their established remote-kick or transition serialization. Tests: `DeepClockTransitionTests` interrupt ordering, refusal and suspend/resume cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 187, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
