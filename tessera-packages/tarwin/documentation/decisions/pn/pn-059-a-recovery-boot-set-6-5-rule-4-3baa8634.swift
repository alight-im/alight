import DocKit

/// DocKit conversion of `PN-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-059 — A recovery boot set (§6.5 rule 4) is built and booted: recovery/RecoveryBootSet links…", path: "tarwin/decisions/pn/pn-059-a-recovery-boot-set-6-5-rule-4-3baa8634")
enum DecisionPN059ARecoveryBootSet653BAA8634 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A recovery boot set (§6.5 rule 4) is built and booted: `recovery/RecoveryBootSet` links the recovery program as a kernel image (static position-independent, image base zero, protection classes on their own pages, relative relocations only), and `run.sh` has `tarboot`'s own tools sign it and pack it as the kernel of `BOOT-RECOVERY`, then starts `tarboot`'s SoC payload on QEMU's `virt` (aarch64, a TPM, the chain stating the recovery key held). `tarboot` verifies and measures the set and enters the kernel under §6.6. The entry (`aarch64/Entry.S`) runs at the physical placement with only program-counter-relative code until it has mapped the image at the virtual base `tarboot` drew (read from the one relocated word the image carries), code read-only and executable, constants read-only, data writable and never executable, and the machine's devices and RAM at their physical addresses, never executable; it stays at EL2 with `HCR_EL2.E2H`. `Kernel.swift` decodes the boot information block with `TarwinBoot`, refuses a producer outside its train window, and serves only when the block's slot is 2 (recovery): started as slot A's or B's kernel it stops. The memory map and the previous kernel's panic record are the ones the block states. The composition under it is the probe's (PN-057), shared as `serveRecovery` in `LiveRecoveryProbe/Probe.swift`; its device parts are loaded into RAM the device tree reserves (`reserve.py` adds the reservation), so `tarboot` places nothing there. An exception in the recovery kernel records its cause and stops the CPU; `restart` resets through PSCI by SMC.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 gives the capabilities to "the recovery boot set", and until a boot loader had verified one and entered its kernel with the handoff of §6.6, the program had only been started by a harness that told it what it wanted to hear. A recovery kernel that would also serve when booted as a normal slot would be an erase tool reachable without the recovery decision of §6.5. The kernel does not move to EL1 because it runs no user mode and nothing below it; mapping before any compiled code runs means no Swift is ever executed with relocated pointers that name nothing. The storage, key chain, secure element and slot stores remain the probe's models: this decision is about the boot path, not the device.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2823, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
