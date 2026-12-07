import DocKit

/// DocKit conversion of `UP-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-045 — What the kernel entered by a soft reboot checks before it trusts how it was entered…", path: "tarwin/decisions/up/up-045-what-the-kernel-entered-by-a-soft-reboot-e9cd3af0")
enum DecisionUP045WhatTheKernelEnteredByAE9CD3AF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        What the kernel entered by a soft reboot checks before it trusts how it was entered (§29.3 step 4) is one allocation-free function, `acceptSoftReboot` in the module `TarwinUpdateAuthority`, over the machine's memory as that kernel reads it (`SoftRebootPhysicalMemory`: the range or nil). It reads the block with the checks of a boot through `tarboot` and the window of §33.4 (by default `runningTrainWindow`), requires the block's soft-reboot flag, requires the boot set and event log the block names to be memory of the machine, holds the boot set in memory to the log's last event (PCR 12, its SHA-256) and the log's replay of PCR 12 to what the TPM reports, and holds the image at the kernel's address to the boot set's `kernel` member. A kernel that makes the check after it has stored into its data passes `unwrittenImageBytes`, the leading part of its image it has not written since the entry (its code and constants); only that much is compared, and a length of zero or beyond the member is refused. Each refusal has its own case. `acceptHostedSoftReboot` reads the hosted machine's entry once and calls it, and the QEMU probe's new kernel calls it on all three ISAs in place of the copy it had.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.3 says the new kernel is entered "with a boot information block equivalent to `tarboot`'s" and nothing about what makes that block trustworthy: `tarboot` verified the kernel it entered, while a soft reboot is entered by a kernel that may have been compromised after it measured, so the entered kernel can only hold what it was handed to what the TPM recorded. The check existed twice, in hosted code that allocates and in the probe, so no kernel image could use either; and both compared the whole image, which a kernel that has run its first stores can no longer pass.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2131, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
