import DocKit

/// DocKit conversion of `AH-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-040 — Soft reboot on the hosted machine (SoftReboot.swift, section 29.3 step 3).", path: "tarwin/decisions/ah/ah-040-soft-reboot-on-the-hosted-machine-softreboot-swift-ac95836b")
enum DecisionAH040SoftRebootOnTheHostedMachineAC95836B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Soft reboot on the hosted machine (`SoftReboot.swift`, section 29.3 step 3). `HostedMachine.enterKernel(blockAddress:quiesceStarted:)` is the jump through the trampoline. It is made only from the state section 6.6 enters a kernel in, ordinary interrupts masked on the calling CPU and every other CPU parked, stopped or offline, and from memory that is not in self-refresh; otherwise it is refused with the reason and nothing changes. After the jump the machine is over as after a reset (no CPU comes online, the held CPUs halt until the test's `powerOff`), but it has not reset: the domain's memory is untouched, no reset is indicated, and the next machine created on the `HostedResetDomain` reads a `HostedKernelEntry` once (block address, entering CPU, counter at the jump, when quiescing began, how many CPUs are held, watchdog time left). The counter is not reset: the host counter goes on by itself and a manual-counter machine for the next kernel is created at the entry's counter. An armed watchdog goes on counting against the next machine with the deadline it had, and a reset before or after clears both the entry and the carried watchdog, since firmware ran. Interrupt-controller state is not carried: the next kernel programs its own. A CPU brought online while a jump is being checked is refused, so a jump and a CPU still running the old kernel never both happen. `HostedSoftRebootHardware` has the members of `SoftRebootPlatform` that need only the machine (`now`, `maskInterrupts`, `parkSecondaryCPUs`, `enterKernel`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 29.3 says the kernel masks interrupts, parks secondary CPUs and jumps into the new kernel with a boot information block equivalent to `tarboot`'s, without saying what the machine keeps across the jump. Hardware keeps everything firmware would have reinitialized, so the model keeps memory, the counter and the watchdog and reports no reset; refusing a jump from any other state turns what on hardware is a second kernel running under a live CPU into a test failure at the call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2048, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
