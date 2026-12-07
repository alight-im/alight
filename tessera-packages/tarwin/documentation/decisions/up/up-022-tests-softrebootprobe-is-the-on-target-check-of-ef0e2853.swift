import DocKit

/// DocKit conversion of `UP-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-022 — tests/SoftRebootProbe is the on-target check of §29.3: on QEMU's reference machine for…", path: "tarwin/decisions/up/up-022-tests-softrebootprobe-is-the-on-target-check-of-ef0e2853")
enum DecisionUP022TestsSoftrebootprobeIsTheOnTargetEF0E2853 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tests/SoftRebootProbe` is the on-target check of §29.3: on QEMU's reference machine for each ISA a kernel image running with translation on and a second processor started performs `softReboot` with a platform that does every step on the machine, and the kernel inside the boot set checks its entry with TarwinBoot's readers (`readHandoff`, the per-ISA entry-state validators, the event-log replay of PCR 12), the consumed slot try, the held second processor and the three-second target. The TPM and slot variable are models kept in machine memory, the boot set is a probe container rather than the §6.3 signed archive, the authority is a harness double, there are no devices to quiesce and the interval ends when the new kernel has accepted the handoff.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §34.1 requires soft reboot to be exercised; step 4 cannot be shown on a host. The limits are stated so the probe is not read as hardware acceptance.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2108, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
