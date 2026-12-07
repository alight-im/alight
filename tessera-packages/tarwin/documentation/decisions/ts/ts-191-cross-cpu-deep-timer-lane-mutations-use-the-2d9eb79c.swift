import DocKit

/// DocKit conversion of `TS-191` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-191 — Cross-CPU deep-timer lane mutations use the AndRemoteNeed composite forms for one-shot…", path: "tarwin/decisions/ts/ts-191-cross-cpu-deep-timer-lane-mutations-use-the-2d9eb79c")
enum DecisionTS191CrossCpuDeepTimerLaneMutations2D9EB79C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Cross-CPU deep-timer lane mutations use the `AndRemoteNeed` composite forms for one-shot and periodic arming, rearming, cancellation, wake-mark mutation, external-source publication and withdrawal. Each accepted mutation computes `DeepRemoteComparatorNeed` before the lane serialization is dropped; refusal returns no evidence. The publishing CPU kicks the owner only when the evidence requires it: no program plus a concrete future window, an earlier concrete window than the owner's program, an already closed window, conversion or clock failure, or unavailable deadline evidence. Cancellation or withdrawal that leaves an already earlier owner program does not kick because that wake is harmless and replans then.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-188 through TS-190 proved owner-local comparator binding, sleep repair and coalescing on the hosted machine, but the foreign-CPU half still depended on every caller remembering to sample `deepRemoteComparatorNeed` while the same lane serialization was held. Dropping that serialization first lets another mutation make the evidence describe a different center state, while forgetting the kick leaves the owner programmed for a later deadline. The composite forms make the ordering structural without letting the publishing CPU write architectural hardware it does not own. Tests: `DeepRemoteKickTests` mutation/evidence, refusal, cancellation and full-center benchmark cases; hosted machine evidence: `HostedDeepTimerMachineTests.testCrossCPUArmKickRepairsOwnerComparatorAndFiresExactly`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 88, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
