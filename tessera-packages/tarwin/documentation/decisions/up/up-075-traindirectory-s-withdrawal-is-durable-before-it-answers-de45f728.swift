import DocKit

/// DocKit conversion of `UP-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-075 — TrainDirectory's withdrawal is durable before it answers: after every stale manifest or…", path: "tarwin/decisions/up/up-075-traindirectory-s-withdrawal-is-durable-before-it-answers-de45f728")
enum DecisionUP075TraindirectorySWithdrawalIsDurableBeforeDE45F728 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TrainDirectory`'s withdrawal is durable before it answers: after every stale manifest or exact edition directory it removed, the publication directory and its ancestors are synchronized before `withdrawTrain` returns true. Hosted file and directory synchronization attempts `F_FULLFSYNC` on macOS before falling back to `fsync` where the volume cannot perform it, and uses `fsync` on the other hosted platforms, for replacement object bytes as well as directory entries. A file or symbolic link at a manifest name is removed with `unlink`; a directory there is foreign damage and refuses the publication rather than being recursively deleted. Exact edition directories remain recursive withdrawals because their whole namespace belongs to the train publication. If the durability barrier fails the withdrawal answers false, so no replacement boot set is written on the strength of a removal a power cut may not keep. Tests: `TrainPublishTests.aWithdrawalReachesItsDurabilityBarrierOnlyAfterTheStaleTrainIsGone`, `TrainPublishTests.aDirectoryAtAManifestNameIsForeignDamageNotARecursiveWithdrawal` and `TrainPublishTests.aWithdrawalWhoseDurabilityBarrierFailsDoesNotAnswerSuccess`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-052 requires stale signed editions to be withdrawn before replacement and UP-073 made replacement objects power-cut ordered, but the hosted withdrawal itself only mutated the namespace. On a copy-updating or metadata-journaled file system the removal of the old manifest was not ordered before the durable rename of the first new boot set, so a power cut inside publication could resurrect a signed manifest whose boot-set digests name objects of another train. The same recursive removal that is correct inside an exact edition directory was too broad at a manifest path, where a directory is not a train object at all. UP-073 also used `fsync` on macOS, which does not carry the power-cut meaning its decision claimed; `F_FULLFSYNC`, with the same fallback shape as TRFS hosted media, is the hosted macOS barrier. The added barrier is one constant path-depth synchronization per non-empty withdrawal, matching the release-time durability cost UP-073 already accepts; recovery-media FAT withdrawal already synchronized the volume in UP-067.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 67, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
