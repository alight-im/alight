import DocKit

/// DocKit conversion of `PR-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-045 — The dispatcher enters an image through tarwin_probe_enter(entry, context, state)…", path: "tarwin/decisions/pr/pr-045-the-dispatcher-enters-an-image-through-tarwin-probe-6dfec52f")
enum DecisionPR045TheDispatcherEntersAnImageThrough6DFEC52F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The dispatcher enters an image through `tarwin_probe_enter(entry, context, state)` (`TarwinProbeEntryAsm/Enter.S`, one routine per architecture), which records the callee-saved registers and the stack pointer in the hit's `ProbeEntryState` (sixteen 64-bit words on the dispatcher's stack, named by the helper frame) and calls the entry with the context as its only argument. A trap whose program counter lies in a recorded image extent while a hit is current on the CPU is that hit's: the architecture's trap handler calls `probeTrapResume(programCounter:cpu:extents:frames:)` and, given an answer, returns from the trap to the answer's program counter (`tarwin_probe_trapped`, which begins with the landing pad) with the answer's argument in the first argument register, the trapped stack pointer and interrupt state unchanged and any pending landing-pad expectation cleared. That routine restores the recorded registers and stack pointer, unwinds the shadow stack to the recorded position and returns `0xff` from `tarwin_probe_enter`. With no answer the trap is the kernel's own. The state's last word carries the shadow stack: the port passes whether the kernel runs with one (AArch64 GCS, RV64 Zicfiss), since reading the shadow-stack pointer faults without it; x64 reads it with `rdsspq`, which answers zero when CET is off. A hit that interrupted another hit has its own state, so a trap unwinds only the hit that trapped.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PR-038 and PR-042 say a probe's trap is a failed hit but not how the dispatcher gets control back: the trapped image's frames hold nothing the kernel can trust to unwind through, and probe text carries no unwind tables (PR-016). Recording the dispatcher's own registers before the call needs nothing from the image, costs a dozen stores a hit, allocates nothing and is the same on every architecture. Resuming at a fixed kernel routine rather than at a saved return address keeps the trap handler from jumping to an address stored in writable memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 378, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
