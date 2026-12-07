import DocKit

/// DocKit conversion of `TS-134` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-134 — The machine side of the lazy units is a nested package, tarwin-sched/ports…", path: "tarwin/decisions/ts/ts-134-the-machine-side-of-the-lazy-units-is-5cc474c6")
enum DecisionTS134TheMachineSideOfTheLazy5CC474C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The machine side of the lazy units is a nested package, `tarwin-sched/ports` (`TarwinSchedPorts`), because it joins `TarwinSched`, which depends on no architecture, to the architecture packages. `LazyVectorMachine` wraps a port's `SchedulerMachine` and sends the three hooks of TS-133 to a `LazyVectorPort`; the kernel supplies each thread's pinned areas through `LazyVectorStorage`, and a unit whose area is missing or too small is refused at first use, so it never enters the mask. On aarch64 (`ArmLazyVectors`, one per CPU): the port publishes the mask to the lower-level access control before any copy or status access, since in the host regime that control also gates the kernel's own SVE and SME instructions, and it writes the control only when the mask differs from the last one it published. SVCR is zero whenever the thread on the CPU has no SME and inside the kernel after a save. An SME area holds the thread's SVCR, the streaming image and the ZA image; a thread in streaming mode has its streaming image saved and not its SVE image, and its ZA image only while ZA is on. At restore the port keeps FPSR across the write that re-enters streaming mode. An SVE first use saves the live registers, clears every bit above the ordinary 128 of each vector and all predicates in the image, and restores it; an SVE trap taken in streaming mode is refused. A copy the hardware refuses, or an area the storage no longer has, sets the sticky `stateLost`, which the composition treats as the loss of that thread's state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The mode change clears the scalable registers and resets FPSR, so the order (ZA, then status, then streaming registers, with FPSR carried over) is the only one that gives a thread back what it had; the ordinary frame restored before the hook already holds the thread's FPSR. A thread that never used SVE may run after one that did, and the bits above its ordinary registers are then the other thread's: clearing them at first use, not at every switch, keeps the switch of threads without the unit free of any scalable copy. Leaving SVCR zero in the kernel keeps kernel vector code (the bracket) out of streaming mode, where most of its instructions are illegal. Known limit: an SVE thread's low 128 bits come from the SVE image, restored after the ordinary frame, so a debugger's off-CPU write to that thread's ordinary vector registers must also be made in the SVE image. The order is tested hosted against a model of the processor's rules (`tarwin-sched/ports/tests/TarwinSchedPortsTests/ArmLazyVectorTests.swift`); `check-embedded.sh` compiles the processor conformer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2471, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
