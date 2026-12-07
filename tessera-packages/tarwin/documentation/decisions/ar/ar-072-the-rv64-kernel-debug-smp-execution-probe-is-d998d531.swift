import DocKit

/// DocKit conversion of `AR-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-072 — The rv64 kernel-debug SMP execution probe is tarwin-arch-rv64/tests/KernelDebugSMPProbe.", path: "tarwin/decisions/ar/ar-072-the-rv64-kernel-debug-smp-execution-probe-is-d998d531")
enum DecisionAR072TheRv64KernelDebugSmpExecutionD998D531 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 kernel-debug SMP execution probe is `tarwin-arch-rv64/tests/KernelDebugSMPProbe`. Hart 1 starts through SBI HSM into the real `tarwin_rv64_secondary_entry` with the package's serialized boot block, installs its own control block, trap vector and stacks, and then both harts execute the two architectural environment-break encodings through the production trap-entry object. Each trap is classified by `rv64KernelDebugTrap` on the hart that took it, resumed after its exact two- or four-byte instruction length through `setDebuggerProgramCounter` and given a recognizable return value through `setDebuggerRegister`; every hit attributes to the trapping hart and to the encoding's own address, and the hart finally returns to the firmware through the architectural stop.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires the debugger to stop every CPU and section 5.1 makes kernel debugging machine-wide, but rv64 has no supervisor-accessible per-hart debug registers — machine mode owns the trigger CSRs — so there is no register image to replicate as on aarch64 (AA-066) and x64 (AX-072). What replication means on rv64 is that one session of planted breaks stops each hart through its own exception machinery: the per-hart control block, exception stack and trap vector the composition installed, not hart 0's. The probe runs in the canonical kernel half so user/cause refusal remains host-modeled in `TarwinArchRv64Tests`. Test evidence: `run.sh` passes on QEMU (`RV64-KERNEL-DEBUG-SMP`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2869, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
