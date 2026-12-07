import DocKit

/// DocKit conversion of `AH-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-069 — Section 10.2 gives the system-call registers of the three hardware architectures and…", path: "tarwin/decisions/ah/ah-069-section-10-2-gives-the-system-call-registers-6615cccb")
enum DecisionAH069Section102GivesTheSystem6615CCCB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 10.2 gives the system-call registers of the three hardware architectures and section 11.3 rule 4 a thread pointer register, and neither has a row for a hosted machine. The hosted row (`HostedSystemCallConvention`, `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SystemCallEntry.swift`) is aarch64's over the 31 general registers of `HostedTrapFrame`: call number in register 16, arguments in 0 to 7, status in 0, detail in 1, values in 2 and 3. The instruction is 4 bytes and the frame's program counter at entry is the address after it, so the instruction section 10.1 checks is at `programCounter - 4`. `HostedMachine.executeSystemCall` stands for user code executing the instruction; it refuses a frame of kernel origin, and after the kernel returns it reports, beside the results, each general register outside the four result registers, the stack pointer, the flags, the thread pointer, the floating-point registers and the enabled vector units' state that differ from before the instruction, and whether the program counter is still the address after it. The thread pointer is a register of each CPU (`userThreadPointer`) that user code may write, held in the thread's frame while the thread is off a CPU and zero on an idle CPU; exception entry copies it into `HostedTrapFrame.threadPointer`, and a different value found there on return is given to the thread that took the exception: its live register when it is still loaded where the handler returns, its saved frame when the handler switched it away.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A hosted kernel's entry code needs one place that says where a call's words are, or each test invents its own and the entry is never exercised as written. aarch64's row is taken because the hosted frame already has its register count and the kernel's first port is aarch64; the return-address convention is aarch64's and x64's (rv64 alone reports the instruction itself). Rule 3 ("every register not used for results is preserved, including floating-point and vector registers") is a property of the kernel's whole call path, sleeping and migration included, so the instruction compares on the CPU the thread resumed on rather than trusting the handler; it reports instead of failing because a kernel legitimately redirects a thread (an exception delivered at a call, section 11.4). The thread pointer is user-writable as `TPIDR_EL0` and `fs` base are; carrying it in the trap frame follows `ArmTrapFrame.userThreadPointer`. Costs are measured by `testCallAndSwitchCostDoNotGrowWithThreadsOrCPUs` at 2 and 200,000 thread frames.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2077, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
