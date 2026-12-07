import DocKit

/// DocKit conversion of `BO-138` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-138 — the startup controller's mutable state scratch is bound to the early-boot composition's…", path: "tarwin/decisions/bo/bo-138-the-startup-controller-s-mutable-state-scratch-is-a4835987")
enum DecisionBO138TheStartupControllerSMutableStateA4835987 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        the startup controller's mutable state scratch is bound to the early-boot composition's evidence memory before the first transition the composition drives or publishes. The controller proves its state disjoint from its own inventory at admission, but it cannot know the immutable handoff block, the immutable memory-map bytes, the admitted usable-memory inventory or the composition's admitted processor-inventory artifacts; every startup-state write the drive performs would silently destroy that evidence. `CPUStartupController` now exposes its exact inventory and state memory extents, and the composition's one controller validation — performed by both the secondary-startup drive before the first doorbell and publication before its all-or-nothing write — refuses overlapping state scratch as exact pre-write evidence (`startupStateOverlapsBootBlock`, `startupStateOverlapsMap`, `startupStateOverlapsMemoryInventory`, `startupStateOverlapsProcessorInventory`). The proof changes no machine or ordering state and consumes no drive attempt: a refusal never reaches the machine, so the machine can never boot over handoff or inventory authority destroyed by the drive itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Every startup-state write the drive performs would silently destroy immutable handoff or inventory evidence the controller cannot know, so the composition must refuse overlapping state scratch as exact pre-write evidence before the first doorbell or publication write; the proof consumes no drive attempt and a refusal never reaches the machine, so the machine can never boot over authority destroyed by the drive itself (§6.7, with BO-136 and BO-137).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 106, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
