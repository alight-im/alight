import DocKit

/// DocKit conversion of `AA-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-067 — A replicated aarch64 kernel-debug session uses…", path: "tarwin/decisions/aa/aa-067-a-replicated-aarch64-kernel-debug-session-uses-4f7c45dd")
enum DecisionAA067AReplicatedAarch64KernelDebugSession4F7C45DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A replicated aarch64 kernel-debug session uses `ArmDebugProcessorSetFeatures.sessionFeatures` (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelDebug.swift`) rather than any one CPU's `ID_AA64DFR0_EL1` decode. The accumulator admits only CPUs whose `DebugVer` implements the Armv8.0 debug architecture and intersects breakpoint count, watchpoint count and the backward-compatible baseline version across every online CPU. Its synthetic feature value is the only feature input a machine-wide `ArmKernelDebugSet` may use. An empty machine, a CPU below the baseline architecture, or CPU-count overflow fails closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.1 and 28.5 support heterogeneous cores and a debug image that can stop the kernel, but do not say how implementation-defined per-CPU breakpoint and watchpoint counts compose. Programming a slot one core does not implement is architecturally undefined, while refusing to debug a heterogeneous machine would make the feature depend on core ordering. The common-count intersection preserves every usable slot that can be programmed identically on all cores; extra slots on some cores remain unavailable to a replicated session until a debugger exposes per-CPU sessions. The baseline-version minimum is conservative because later debug architecture versions add to the Armv8.0 behavior used here. Tests cover heterogeneous-count intersection, rejection after a below-baseline CPU is admitted, and history-independent insertion cost.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2680, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
