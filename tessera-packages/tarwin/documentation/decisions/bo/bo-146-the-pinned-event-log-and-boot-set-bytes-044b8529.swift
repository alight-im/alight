import DocKit

/// DocKit conversion of `BO-146` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-146 — The pinned event-log and boot-set bytes of the admitted measured-boot evidence are…", path: "tarwin/decisions/bo/bo-146-the-pinned-event-log-and-boot-set-bytes-044b8529")
enum DecisionBO146ThePinnedEventLogAndBoot044B8529 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The pinned event-log and boot-set bytes of the admitted measured-boot evidence are composition memory every later write transition is bound against. `admitMeasuredBoot` records both pinned extents at the one successful verification, and all four write-validation sites refuse overlap as exact pre-write `OverlapsEventLog`/`OverlapsBootSet` evidence after the processor-inventory checks, in the same admission order the sites already follow. An unrepresentable pinning extent names no overlap, exactly as the other pinned-artifact proofs treat unrepresentable arithmetic. Every refusal is pre-write, changes no machine or ordering state and consumes nothing, so a corrected scratch still reaches the transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-136 through BO-138 and section 6.7: verification proves the log against the live machine once, but the pinned bytes remain the immutable measurement authority of the boot. The earlier overlap proofs refused the handoff block, the memory-map bytes, the usable-memory inventory and the processor-inventory artifacts while leaving the measured-boot pinning writable, so a publication, inventory-parse, inventory-establishment or startup-state scratch overlapping it would have destroyed the evidence the machine was verified over after verification had already succeeded. The proof cannot begin before admission because the composition cannot know where the caller pinned the log until the pinning is presented for verification; a write before admission that destroys those bytes still fails closed at verification, which reads corrupted rather than substituted evidence. Tests: `EarlyBootCompositionTests` measured-boot pinning overlap cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 36, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
