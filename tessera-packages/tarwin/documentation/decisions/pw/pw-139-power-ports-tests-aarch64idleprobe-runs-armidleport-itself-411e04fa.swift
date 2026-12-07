import DocKit

/// DocKit conversion of `PW-139` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-139 — power-ports/tests/Aarch64IdleProbe runs ArmIdlePort itself on QEMU rather than…", path: "tarwin/decisions/pw/pw-139-power-ports-tests-aarch64idleprobe-runs-armidleport-itself-411e04fa")
enum DecisionPW139PowerPortsTestsAarch64idleprobeRunsArmidleport411E04FA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `power-ports/tests/Aarch64IdleProbe` runs `ArmIdlePort` itself on QEMU rather than re-proving only the architecture primitive. The probe reuses the architecture package's aarch64 firmware-idle boot harness and EL3 firmware stand-in, changing only the pass marker when it builds its copy of the boot assembly. Through the port it proves that WFI ends on the CPU's timer without a firmware call or a suspend block; that a firmware-capable port admits `CPU_SUSPEND` states while a blockless port does not; that MONITOR/MWAIT and port-read entries are rejected; that a power-state word outside the firmware-reported layout never reaches firmware; that interrupts already unmasked or vector state still live refuse entry before firmware is called; that standby, overtaken power-down and real power-down states wake through the timer; that a firmware `invalidParameters` answer becomes `IdleStay.rejected`; and that a state whose firmware really discards the CPU still returns with the suspend block's registers, system state, translation arrangement and pointer-authentication keys restored. The build uses the same queued Embedded Swift toolchain selection as PW-137.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Hosted tests can enumerate the port's pure admission and outcome mapping, but they cannot prove that the adapter still makes the exact firmware call when the CPU is really powered off and restarted at its resume entry. Reusing the machine harness keeps one owner for the bare-metal transition, EL3 stand-in and register-loss mechanics while moving the boundary under test to the power port, which is the object the kernel composition uses. QEMU is evidence for the emulated CPU and firmware contract, not a physical suspend result. Rejected alternatives recorded with the package decision: Testing only `ArmPSCIClient.enterIdle` again in this package (rejected: it would not cover the port's admission and outcome mapping). Copying the boot assembly into power-ports (rejected: two owners would drift in the one hardware contract). Declaring the aarch64 port machine-proven from the architecture probe alone (rejected: the integration object itself was never executed).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 193, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
