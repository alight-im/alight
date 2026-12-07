import DocKit

/// DocKit conversion of `PW-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-095 — X64HaltIdlePort is the port of an x64 CPU without usable MONITOR/MWAIT: its…", path: "tarwin/decisions/pw/pw-095-x64haltidleport-is-the-port-of-an-x64-cpu-006608e1")
enum DecisionPW095X64haltidleportIsThePortOfAn006608E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `X64HaltIdlePort` is the port of an x64 CPU without usable MONITOR/MWAIT: its architectural wait is `sti; hlt; cli` in this package's own assembly (`TarwinPowerPortsX64Asm`), with the optional VERW buffer overwrite before it. The CPU's wake is `X64IdleInterruptWake`, two atomic words in pinned memory: a waker advances the sequence (`signal()`) and sends the CPU an interrupt when that returns true; the CPU marks itself waiting with an atomic exchange, reads the sequence again and waits only if it is what the idle loop read (`x64InterruptWait`), and clears the mark when the wait is over. With interrupts unmasked the port reports `woken` and does not wait.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        HLT ends only on an interrupt. STI holds interrupts off for one more instruction, so an interrupt that arrives after the loop's last look is taken by the HLT that follows and not before it; a bare HLT with interrupts masked, all `tarwin-arch-x64` offers, would sleep through it. The exchange and the waker's locked add are totally ordered, so either the waker sees the mark and sends the interrupt or the CPU sees the advance and does not wait; a plain store could sit in the store buffer while the CPU read a stale sequence. A waker of a CPU that is running pays one locked add and one load and sends nothing. The assembly is here because the architecture package belongs to another owner and the pair is three instructions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1879, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
