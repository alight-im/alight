import DocKit

/// DocKit conversion of `PN-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-043 — The cause of a kernel fault: the syndrome word is ESR_EL1 on aarch64, the vector in the…", path: "tarwin/decisions/pn/pn-043-the-cause-of-a-kernel-fault-the-syndrome-052dde33")
enum DecisionPN043TheCauseOfAKernelFault052DDE33 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The cause of a kernel fault: the syndrome word is ESR_EL1 on aarch64, the vector in the high half and the error code in the low half on x64, and scause on rv64. The address is reported only when the fault has one: on aarch64 for data and instruction aborts whose syndrome does not mark FAR invalid, a misaligned program counter and a watchpoint; on x64 for a page fault (CR2); on rv64 for page faults, access faults and misaligned addresses (stval). Otherwise it is zero and the raw register stays in the capture. A synchronous tag-check fault on aarch64 is `tagCheck` (`TARWIN-P0003`). A trap instruction (`brk` on aarch64; `ud2`, which raises an invalid opcode, or `int3` on x64; `unimp`, which raises an illegal instruction, or `ebreak` on rv64) is a kernel trap with the site's section 35 number when the composition's trap-site lookup knows the program counter, and an unexpected kernel fault when it does not. Machine checks, SErrors and rv64 hardware-error exceptions are not classified here.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        FAR, CR2 and stval hold stale or unrelated values for the other faults (an illegal instruction's bits on rv64), and a wrong address in the cause misleads more than none. x64 has no syndrome register, and the error code alone does not say which fault it belongs to. §30.1 names corruption detected by tagging and kernel traps as causes of their own (PN-003 covers a number that is not a panic code). The instructions are the ones the compiler emits for a trap on each target and each target's breakpoint; the site table, keyed by program counter, is what decides, so an invalid opcode nobody registered stays an unexpected fault. The ports already report machine checks as a disposition separate from `kernelPanic`, and their cause needs the platform's error record, which no trap frame holds.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2807, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
