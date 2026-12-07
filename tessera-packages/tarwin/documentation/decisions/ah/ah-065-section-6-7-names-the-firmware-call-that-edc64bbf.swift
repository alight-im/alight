import DocKit

/// DocKit conversion of `AH-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-065 — Section 6.7 names the firmware call that starts a secondary CPU on each architecture…", path: "tarwin/decisions/ah/ah-065-section-6-7-names-the-firmware-call-that-edc64bbf")
enum DecisionAH065Section67NamesTheFirmwareEDC64BBF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 6.7 names the firmware call that starts a secondary CPU on each architecture (PSCI `CPU_ON`, INIT-SIPI-SIPI or the ACPI wakeup mailbox, SBI HSM `hart_start`) and section 6.6 has every other CPU held at kernel entry; neither says what holds and starts the CPUs of a hosted machine, where `start(cpu:)` put one online at once and could not fail. `HostedMachine.installStartFirmware` (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/CPUStart.swift`) gives the machine one firmware with the shape the three share: `startCPU(_:entry:context:)` is made on a running CPU, returns without waiting, and answers `success`, `alreadyOn`, `onPending`, `invalidParameters`, `invalidAddress`, `denied`, `internalFailure` or `notSupported`; `cpuPowerState` answers `on`, `off` or `onPending`. An entry is an address the kernel declared with `declareSecondaryEntry(at:)`, aligned to four bytes, whose closure runs with the context word; any other address is `invalidAddress`. The CPU arrives one `startLatency` later on the machine counter, on a host thread the firmware makes, in the state of `enter(cpu:)` (ordinary interrupts masked, per-CPU base zero, no execution control). Returning from the entry is the CPU going off; there is no separate `CPU_OFF` call. `setCPUStartFault` makes the platform answer `denied` or `internalFailure` for a CPU, or accept the start and never deliver it, in which case the CPU stays `onPending` for the machine's life. `enterKernel` is refused `secondaryRunning` while any CPU is `onPending`, and `startCPU` is `denied` once the machine has reset or is entering its next kernel; a start overtaken by a reset, by memory self-refresh or by the CPU being put online directly is counted by `cpuStartFailureCount` and runs nothing. The firmware is installed before the first accepted start and not changed after. `start(cpu:)` and `enter(cpu:)` are unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A kernel's bring-up code has three things to get right that an immediate, infallible start hides: the call returns before the CPU runs, so the caller must wait with a bound; a CPU can be refused or never arrive, and the rest must still come up; and the CPU arrives with nothing enabled, so section 6.7's "enables its security features before it runs any other kernel code" is observable only if arrival is in the bare entry state. Host code has no addresses to jump to, so the kernel declares what is at an address; refusing an undeclared one is PSCI's `INVALID_ADDRESS`. Latency on the machine counter keeps a manual-counter test exact. No `CPU_OFF` because a host thread cannot be ended from inside a call (the same limit as `reset`); returning from the entry is the only honest way off. A pending CPU would arrive in the old kernel's code after a soft reboot, which is why the jump is refused rather than left to the caller to remember. Keeping `start(cpu:)` means none of the packages that use the hosted machine changes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2073, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
