import DocKit

/// DocKit conversion of `AX-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-072 — The x64 kernel-debug SMP execution probe is tarwin-arch-x64/tests/KernelDebugSMPProbe.", path: "tarwin/decisions/ax/ax-072-the-x64-kernel-debug-smp-execution-probe-is-fc82b931")
enum DecisionAX072TheX64KernelDebugSmpExecutionFC82B931 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 kernel-debug SMP execution probe is `tarwin-arch-x64/tests/KernelDebugSMPProbe`. One `X64KernelDebugSet` — an execution breakpoint in slot 0 and an eight-byte write watchpoint in slot 1 — is programmed on two CPUs through the production register boundary, and each CPU takes its matches through the real vector entries and trap frame: the remote CPU first, then the boot CPU. The execution-breakpoint fault reports the breakpoint's own address as its RIP before the target runs; the handler lifts the session to the same image with the breakpoint removed, so the watchpoint keeps its slot and resumption executes the target exactly once. The write watchpoint reports as a trap after its store completes, on the CPU that stored, with DR6/DR7 slot attribution identical on both CPUs; the replicated registers read back exactly the session image, and after a reset the target executes on both CPUs without a further hit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires the debug image to replicate one session to every CPU and section 5.1 makes the debugger's evidence per-CPU architectural state, but does not state how replication is evidenced on x64. aarch64 has the equivalent evidence in `KernelDebugSMPProbe` (AA-066, AA-067); x64 has no feature-count intersection because the four registers are architecturally fixed, so replication itself — identical register images, per-CPU attribution of every event — is the whole machine-wide boundary. The probe boots its second CPU through the harness trampoline, as every x64 SMP probe does (AX-066); the production trampoline is CET-gated and this machine has no CET. Test evidence: `run.sh` passes on QEMU/KVM (`X64-KERNEL-DEBUG-SMP`). Under QEMU 6.2 TCG `-cpu max` the harness exits before reporting, exactly as the x64 IPI probe does, so KVM or a newer TCG is the execution machine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2874, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
