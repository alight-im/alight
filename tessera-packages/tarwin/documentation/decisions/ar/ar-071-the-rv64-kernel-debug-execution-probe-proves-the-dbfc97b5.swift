import DocKit

/// DocKit conversion of `AR-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-071 — The rv64 kernel-debug execution probe proves the architecture register and…", path: "tarwin/decisions/ar/ar-071-the-rv64-kernel-debug-execution-probe-proves-the-dbfc97b5")
enum DecisionAR071TheRv64KernelDebugExecutionProbeDBFC97B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 kernel-debug execution probe proves the architecture register and classification boundary, not debugger packet policy: both architectural environment-break encodings execute through the production trap-entry object, the composition dispatcher decodes the bytes at the stopped kernel-half `sepc` with `rv64KernelDebugTrap`, resumes by the exact two- or four-byte instruction length through `setDebuggerProgramCounter`, and returns a recognizable value written with `setDebuggerRegister`. Instruction bytes are loaded one byte at a time because a compressed break is only two-byte aligned. The probe runs in the canonical kernel half so user/cause/canonical-half refusal remains host-modeled rather than silently bypassed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires kernel debugging but does not define how rv64 break-instruction evidence is separated from the GDB-stub composition. RISC-V trigger CSRs are machine-mode, so supervisor execution evidence cannot prove hit bits; proving the two architectural instruction encodings, exact resumption and frame mutation is the largest supervisor-owned boundary that does not fabricate machine state. Packet framing, stopping every hart and release-image exclusion remain composition responsibilities. Test evidence: `tarwin-arch-rv64/tests/KernelDebugProbe/run.sh` passes on QEMU.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2868, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
