import DocKit

/// DocKit conversion of `PW-138` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-138 — power-ports/tests/Rv64IdleProbe runs RvIdlePort itself on QEMU rather than re-proving…", path: "tarwin/decisions/pw/pw-138-power-ports-tests-rv64idleprobe-runs-rvidleport-itself-on-996ed9fb")
enum DecisionPW138PowerPortsTestsRv64idleprobeRunsRvidleport996ED9FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `power-ports/tests/Rv64IdleProbe` runs `RvIdlePort` itself on QEMU rather than re-proving only the architecture primitive. The probe reuses the architecture package's rv64 firmware-idle machine harness and firmware stand-in, changing only the pass marker when it builds its copy of the boot assembly. Through the port it proves that WFI ends on the hart's timer without a firmware call or a suspend block; that a firmware-capable port admits `hart_suspend` states while a blockless port does not; that MONITOR/MWAIT and port-read entries are rejected; that interrupts already unmasked refuse entry before firmware is called; that retentive and non-retentive states wake after the comparator they were given; that a pending wake does not take the hart down; that a reserved parameter never reaches firmware while a firmware `notSupported` answer becomes `IdleStay.rejected`; and that a state whose firmware really discards the hart still returns with the suspend block's registers, interrupt file, hypervisor state and shadow stack restored. The build uses the same queued Embedded Swift toolchain selection as PW-137.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Hosted tests can enumerate the port's pure admission and outcome mapping, but they cannot prove that the adapter still makes the exact firmware call when the hart is really powered off and restarted at its resume entry. Reusing the machine harness keeps one owner for the bare-metal transition and firmware-loss mechanics while moving the boundary under test to the power port, which is the object the kernel composition uses. QEMU is evidence for the emulated hart and firmware contract, not a physical suspend result. Rejected alternatives recorded with the package decision: Testing only `enterRvFirmwareIdle` again in this package (rejected: it would not cover the port's admission and outcome mapping). Copying the boot and firmware assembly into power-ports (rejected: two owners would drift in the one hardware contract). Declaring the rv64 port machine-proven from the architecture probe alone (rejected: the integration object itself was never executed).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 198, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
