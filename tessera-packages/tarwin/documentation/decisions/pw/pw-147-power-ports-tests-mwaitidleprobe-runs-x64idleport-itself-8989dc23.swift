import DocKit

/// DocKit conversion of `PW-147` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-147 — power-ports/Tests/MwaitIdleProbe runs X64IdlePort itself on QEMU rather than re-proving…", path: "tarwin/decisions/pw/pw-147-power-ports-tests-mwaitidleprobe-runs-x64idleport-itself-8989dc23")
enum DecisionPW147PowerPortsTestsMwaitidleprobeRunsX64idleport8989DC23 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `power-ports/Tests/MwaitIdleProbe` runs `X64IdlePort` itself on QEMU rather than re-proving only the architecture primitive. The probe uses the architecture package's bare-metal interrupt-entry harness and local APIC timer, with the pass marker and owned table storage changed for the power port. Through the port it proves that malformed wake blocks are refused; that firmware, port-read and unenumerated MONITOR/MWAIT states are rejected before the instruction runs; that interrupts already unmasked leave nothing waiting; that a wake-word store made after the idle loop looked ends the pass without a wait; that architectural and table-described MWAIT entries wake on the real timer with caller-held registers intact; that the interrupt is taken inside the wait where the processor lacks the interrupt-break extension and held pending until the caller unmasks where hardware really has it; and that `CPUIdleStateSet.enterIdle` withdraws the unenumerated deep state, falls back to the table's MWAIT state and counts every stay. QEMU's emulated CPU enumerates the extension but faults when MWAIT uses it, so the emulated run describes the same CPU with taken-interrupt delivery and the held-pending form runs only under hardware virtualization on a host that has it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Hosted tests cover the port's admission arithmetic and outcome mapping, and the architecture probe covers MWAIT itself, but neither proves that the production port joins the two correctly when the interrupt really arrives inside or after the wait. Reusing the machine harness keeps one owner for the bare-metal interrupt-entry contract while moving the boundary under test to the object the kernel composition uses. QEMU is evidence for the emulated CPU contract, not proof of a physical processor's power state.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Testing MWAIT only in the architecture package (rejected: the power port's admission, expected-word and outcome mapping would remain unexecuted on a machine). Using the enumerated interrupt-break extension in TCG despite its fault (rejected: the probe would test QEMU's inconsistency rather than the port). Running only held-pending hardware (rejected: most virtual machines have exactly the taken-interrupt form the port must use).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 130, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
