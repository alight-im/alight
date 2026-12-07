import DocKit

/// DocKit conversion of `TS-133` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-133 — The scheduler's per-thread mask is the one record of the lazy units a thread has used…", path: "tarwin/decisions/ts/ts-133-the-scheduler-s-per-thread-mask-is-the-51e33d56")
enum DecisionTS133TheSchedulerSPerThreadMask51E33D56 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The scheduler's per-thread mask is the one record of the lazy units a thread has used (section 12.10 rule 3), and the scheduler hands it to the machine. `SchedulerMachine` gains three requirements with defaults: `saveExtendedVectors(thread:mask:)`, called after `save(thread:)` at a switch away from a thread whose mask is not zero; `restoreExtendedVectors(thread:mask:)`, called after `restore(thread:)` at every switch to a thread, with a mask that may be zero; and `enableExtendedVector(_:thread:mask:)`, which answers whether the machine gave the running thread a unit. `SchedulerHeart.extendedVectorFirstUse(_:thread:now:)` takes a first-use trap: it asks the machine first and adds the unit to the mask only when the machine enabled it, and it answers `.alreadyEnabled` without touching the machine for a unit already in the mask. The outermost kernel floating-point bracket saves the running thread's units after its ordinary state and restores them after it; a nested level copies the ordinary state only, and `enterKernelFloatingPoint()` is refused while the outermost level is copying units out or back. The default hooks save nothing and refuse every unit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The machine's `save` and `restore` are called under the run queue's serialization and cannot ask the scheduler for the mask, so a machine either kept a second mask of its own (which migration would not carry) or saved every unit for every thread. Passing the mask makes migration preserve it with no further mechanism, since the destination CPU's machine is told the same mask at the first switch. The empty mask is published too because the previous thread's units would otherwise stay usable by the next one. Machine first, mask second, keeps the mask from naming a unit whose state has no storage. A trap for a unit already enabled is not a first use (on aarch64 an SME trap also reports an instruction that is illegal in the current mode), and re-executing would trap forever. Kernel vector code overwrites the low part of the scalable registers and cannot run in streaming mode, so the bracket must move the units out; they have one save area per thread, not one per nesting level, hence the refusal while that area is being written or read. The defaults keep every existing machine correct: one that enables no unit is never asked to save one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2470, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
