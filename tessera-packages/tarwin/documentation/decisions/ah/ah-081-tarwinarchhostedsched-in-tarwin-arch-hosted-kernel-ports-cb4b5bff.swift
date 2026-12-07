import DocKit

/// DocKit conversion of `AH-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-081 — TarwinArchHostedSched (in tarwin-arch-hosted/kernel-ports) is the scheduler's…", path: "tarwin/decisions/ah/ah-081-tarwinarchhostedsched-in-tarwin-arch-hosted-kernel-ports-cb4b5bff")
enum DecisionAH081TarwinarchhostedschedInTarwinArchHostedKernelCB4B5BFF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinArchHostedSched` (in `tarwin-arch-hosted/kernel-ports`) is the scheduler's conformance target: `HostedSchedulerMachine` as tarwin-sched's `SchedulerMachine` and `HostedCounterSource` as its `SchedulerCounterSource`. The lazy-unit split is real rather than defaulted. At a thread switch the machine's `save(thread:)` and `restore(thread:)` move every used unit with the ordinary frame, so the switch-time `saveExtendedVectors` has nothing left to save; at the outermost kernel floating-point bracket the same calls do have work, which the machine performs in `saveExtendedUnits`/`restoreExtendedUnits`: the user's units move beside the frame and the live registers are cleared, so kernel register use inside the bracket can neither leak into user state nor read it. The trap seam is `enableExtendedUnit(_:forThread:)`: the hosted model enables a unit when the first-use trap is taken, before the kernel's handler runs, so the handler's `enableExtendedVector` through the conformance is the confirmation the scheduler's mask waits for — an idempotent enable that performs the zeroed first-use enablement itself when a composition wires the trap differently, refuses a thread that is not the loaded one as a counted frame fault, and refuses a unit the CPU does not offer without a fault, because that refusal is the scheduler's ordinary `.refused` answer rather than a misuse.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 rule 3 fixes the lazy-unit contract (one trap per thread and unit, units in the switch mask only after the machine admits them) and section 12.10 item 2 the kernel floating-point bracket, but neither prescribes how a hosted model orders trap enablement against the kernel's handler. Enabling at the trap keeps the model's `useExtendedUnit` one primitive a test can drive without a kernel, while the idempotent confirmation keeps the state the scheduler observes identical either way; making the bracket save real, rather than a protocol default, is what lets a hosted test prove the user-state isolation the bracket exists for. `SchedulerPortTests` drives the unmodified `SchedulerHeart` over the machine: switches moving real frames with exact floating-point isolation, machine-counter accounting opening after restore and closing before save, nested kernel floating-point brackets restoring exact user state, a first-use trap through the heart entering the mask once and the unit state travelling with the thread, the bracket putting the user's units aside, and trap misuse refused without entering the mask.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2007, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
