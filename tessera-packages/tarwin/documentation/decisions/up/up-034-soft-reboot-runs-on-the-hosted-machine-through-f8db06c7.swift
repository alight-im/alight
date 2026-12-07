import DocKit

/// DocKit conversion of `UP-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-034 — Soft reboot runs on the hosted machine through TarwinUpdateHosted.", path: "tarwin/decisions/up/up-034-soft-reboot-runs-on-the-hosted-machine-through-f8db06c7")
enum DecisionUP034SoftRebootRunsOnTheHostedF8DB06C7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Soft reboot runs on the hosted machine through `TarwinUpdateHosted`. `HostedSoftRebootPlatform` is the sequence's platform there: the clock, interrupt mask, CPU parking and jump are the hosted architecture port's (`HostedSoftRebootHardware`, AH-040); the memory kept for soft reboot is a range of the machine's reset domain, laid out by `SoftRebootLayout` with no translation pages (the hosted jump is the machine's own and needs no trampoline or identity root); the boot set is read from the slot's `BootSetStore` into that range, and one that does not fit is reported unavailable; PCR 12 goes through `UpdateMeasurements` over the event log in machine memory; the next kernel's image is the archive's `kernel` member placed at a page boundary chosen from fresh host entropy, with this kernel's own image released to it; applications and devices are two small protocols (`SoftRebootLifecycle`, `SoftRebootDevices`) the system on the machine supplies. The entered kernel calls `acceptHostedSoftReboot` before anything else: it reads the machine's entry once, reads the block with TarwinBoot's `readHandoff` and its own 52-train window, requires the soft-reboot bit, and refuses unless the last event of the log is PCR 12 extended with the hash of the boot set now in memory, the log replays to the PCR 12 value the TPM reports, and the image at its physical base equals that boot set's `kernel` member. The three-second target is evaluated on the machine counter, which the jump does not reset.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.3's steps were proven against test platforms and the QEMU probe only; the hosted machine is what every kernel package composes and tests on, and it models exactly the entry state step 3 requires (AH-040 refuses a jump with interrupts unmasked or a CPU running). The arrival check is the hosted counterpart of what the probe's new kernel asserts: memory is the only thing carried across the jump, so a kernel must not trust a boot set, log or image there that the measurement does not cover. Host entropy stands in for the kernel's generator, which is another package's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2120, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
