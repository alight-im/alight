import DocKit

/// DocKit conversion of `TS-173` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-173 — Owning-CPU timer mutations in tarwin-time/deep have mutation-and-replan forms: arm…", path: "tarwin/decisions/ts/ts-173-owning-cpu-timer-mutations-in-tarwin-time-deep-489a07c3")
enum DecisionTS173OwningCpuTimerMutationsInTarwin489A07C3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Owning-CPU timer mutations in `tarwin-time/deep` have mutation-and-replan forms: arm, periodic arm, rearm, cancellation, lane-source publication and source withdrawal each update the deadline center and reprogram the same CPU's one-shot comparator before the serialized operation returns. A remote publisher instead evaluates `deepRemoteComparatorNeed` under the lane serialization; it kicks only for a missing or earlier compare, an already closed window, conversion/clock failure or newly possible uncertainty, never merely because the existing compare is earlier than the new window. Idle evidence uses `deepTimerLaneIdleWakePlan`, in which unproven deadline evidence dominates every concrete window. CPU-accounting publication helpers now require a Monotonic center registration because their conversion is meaningful only on the clock that advances with execution.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.2 requires deadlines on the per-CPU architectural comparator but does not state how a mutation reaches it when the caller and the owning CPU differ. Leaving arming and programming as unrelated operations lets a timer exist with no wake behind it; always kicking makes cancellation and later-deadline hot paths cost an inter-processor interrupt without improving correctness. The exact earlier-or-needed rule is the minimal remote decision under the one calibrated counter epoch. Uncertainty cannot be represented as a Boot instant, so idle prediction must fail closed while concrete comparator evidence remains useful. Tests: `DeepTimerLaneTests` mutation/replan cases and `DeepRemoteKickTests`; benchmark: `testRemoteKickEvidenceBenchmark`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3090, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
