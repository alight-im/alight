import DocKit

/// DocKit conversion of `AR-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-054 — The rv64 kernel IPIs are live and complete: rvClaimExternalInterrupt claims the next…", path: "tarwin/decisions/ar/ar-054-the-rv64-kernel-ipis-are-live-and-complete-81ed4404")
enum DecisionAR054TheRv64KernelIpisAreLive81ED4404 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 kernel IPIs are live and complete: `rvClaimExternalInterrupt` claims the next identity of the hart's supervisor interrupt file in one `stopei` read-and-write; `Rv64OrdinaryInterruptMask` is the mask AR-046 names, a kcore `KernelInterruptMask` that raises `eithreshold` to stop's successor and clears sie.STIE and sie.SSIE, leaving sstatus.SIE and sie.SEIE as they are, and restores what it found; `stopThisRvHart` returns the running hart to firmware through HSM `hart_stop`. `tests/IPIProbe/run.sh` proves them on two QEMU harts: hart 1 is started with `startStoppedRvHart` into `tarwin_rv64_secondary_entry` with a boot block `RvSecondaryBootBlock` serializes; a reschedule reaches only the hart named; a kcore remote call (KC-024) runs on the other hart and its routine sends an IPI back; three calls posted while the target holds an `InterruptMaskingSpinLock` over sstatus.SIE ask for one interrupt, which stays pending in the file until the unlock and then runs all three oldest first; a reschedule waits for the end of a section under the ordinary mask; stop arrives inside such a section with the reschedule still pending, the hart stops through HSM, and it takes nothing afterwards. The interrupt files, the message write and HSM are performed by the probe's machine-mode firmware on QEMU's `spike` machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.3 names the three IPIs and says stop is delivered while ordinary interrupts are masked; AIA has no non-maskable interrupt, so the mask must leave the external interrupt open and hold the rest. A threshold only filters the interrupt file, so the timer and software interrupts, which do not pass through it, are held by their sie bits. A claim that read `stopei` and cleared the pending bit separately could drop a message that arrived between. The emulator available has no IMSIC and no SBI firmware with HSM for it: the firmware keeps the illegal-instruction and store-access-fault exceptions and performs the instruction against a 63-identity file per hart, which is what the hardware does. The `virt` machine's PLIC owns the supervisor external interrupt, so firmware cannot drive it there; `spike` has no PLIC. The target reports its own pending IPIs because one hart cannot read another's file.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2433, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
