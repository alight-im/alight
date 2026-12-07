import DocKit

/// DocKit conversion of `TS-176` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-176 — Deep UTC timer queues use the same bounded exact ownership transfer as lane-owned Monotonic and Boot queues.", path: "tarwin/decisions/ts/ts-176-deep-utc-timer-queues-use-the-same-bounded-61cc4052")
enum DecisionTS176DeepUtcTimerQueuesUseThe61CC4052 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deep UTC timer queues use the same bounded exact ownership transfer as lane-owned Monotonic and Boot queues. UTC deadlines themselves are never projected or rewritten for migration; only the already-coalesced Boot window is republished into the source and destination deadline centers after ownership moves. The composed migration validates both Boot-domain center registrations before destructive export, emits UTC-source-key to destination-key evidence, and reprograms only the destination comparator in its mutation-and-replan form.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UTC queues are per-CPU external deadline sources, so CPU offline and scheduler-directed migration otherwise either drop wall-clock timers or cancel and re-arm them, losing exact phase, slack width, wake marks and cancellation evidence. Validating lane keys first preserves the no-drop rule, while keeping UTC as the stored clock prevents a clock step or slew during migration from changing a user's wall-clock deadline. Republishing both centers in the same serialization keeps comparator evidence exact without scanning timer storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 252, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
