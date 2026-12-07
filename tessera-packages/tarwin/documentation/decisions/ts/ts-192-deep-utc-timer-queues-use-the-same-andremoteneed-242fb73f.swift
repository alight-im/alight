import DocKit

/// DocKit conversion of `TS-192` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-192 — Deep UTC timer queues use the same AndRemoteNeed mutation boundary as lane-owned timers…", path: "tarwin/decisions/ts/ts-192-deep-utc-timer-queues-use-the-same-andremoteneed-242fb73f")
enum DecisionTS192DeepUtcTimerQueuesUseThe242FB73F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deep UTC timer queues use the same `AndRemoteNeed` mutation boundary as lane-owned timers when a CPU other than the lane owner arms, rearms, cancels or changes a wake mark. Each form validates the live Boot center registration before touching the queue, publishes the exact post-mutation UTC-to-Boot projection and returns the serialized `DeepRemoteComparatorNeed`; refusal before mutation returns no evidence. Cancellation can publish explicit uncertainty when the clock is unreadable, while wake-mark mutation remains awake-comparator-neutral but cannot hide conversion uncertainty or an unprogrammed owner.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-191 serialized remote evidence for lane-owned timers and external publications, but UTC queues still required mutation, projection and kick evidence as separate calls. Dropping lane serialization anywhere in that sequence could make evidence describe another mutation, while forgetting projection left the owner programmed for a deadline that no longer existed. The composite forms close that hole without letting the publishing CPU write architectural hardware it does not own. Tests: `DeepUTCQueueTests` remote arm, mutation, refusal and uncertainty cases; benchmark: `testUTCRemoteMutationEvidenceBenchmark`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 63, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
