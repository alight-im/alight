import DocKit

/// DocKit conversion of `AR-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-058 — The rv64 context switch puts the suspended thread's return address on its shadow stack…", path: "tarwin/decisions/ar/ar-058-the-rv64-context-switch-puts-the-suspended-thread-f1341ac0")
enum DecisionAR058TheRv64ContextSwitchPutsTheF1341AC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 context switch puts the suspended thread's return address on its shadow stack (`sspush ra`) before it saves `ssp`, and after loading the resumed context's return address pops and checks it (`sspopchk ra`) before anything returns through it. `tarwin_rv64_context_init` writes the new thread's first return address, the thread entry, into the word at the given shadow-stack pointer with `ssamoswap.d`; `rv64PublishInitialSupervisorShadowStack` is removed and `rvInitialSupervisorShadowStackPointer(shadow:sv57:)` only names that word. The pointer a caller passes is therefore the last word of the thread's shadow stack and never its end; the kernel composition (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchRv64.swift`) passed the end, and gave the thread it was starting the shadow stack of the stage it was leaving. With the check live that second start was refused (software-check exception, stval 3, at the memory stage of `boot-check.sh rv64` on QEMU 10.1): the stage being left pushes its return address onto the very word the new thread is to pop. The composition now starts each thread on the lane the stage being left is not on (two thread lanes above the trap lane in the boot shadow-stack storage), and the boot check reaches the memory stage with no exception.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        AR-003 and AR-028 said the switch's `ret` checks the return word, but a RISC-V `ret` checks nothing: only `sspopchk` does, and the switch had neither instruction, so a context block (ordinary writable memory) could redirect a thread with no shadow-stack fault, and the prepared word was never consumed. The publication moved into initialization because the thread entry is a local symbol of the assembly: the composition could not have supplied its address.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2451, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
