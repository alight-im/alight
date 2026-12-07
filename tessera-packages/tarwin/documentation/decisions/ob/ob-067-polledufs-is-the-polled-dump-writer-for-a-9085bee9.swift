import DocKit

/// DocKit conversion of `OB-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-067 — PolledUfs is the polled dump writer for a UFS boot device…", path: "tarwin/decisions/ob/ob-067-polledufs-is-the-polled-dump-writer-for-a-9085bee9")
enum DecisionOB067PolledufsIsThePolledDumpWriter9085BEE9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PolledUfs` is the polled dump writer for a UFS boot device (`debug-image/Sources/TarwinDebugImage/PolledUfs.swift`), standard host controller interface only. It requires the single-doorbell mode (CAP.LSDBS clear) and a work area the controller can address, disables and re-enables the controller, which drops the storage driver's transfer list and the link, and starts the link, resetting again and retrying twice when start-up fails or shows no device. It then raises the link from the low-speed mode a reset leaves: fast mode in both directions on every connected lane at the lower of the two ends' highest high-speed gears and a cap the composition gives (`PolledUfsLink`, by default gear 3, series B); a cap of zero, or an end with no high-speed gear, keeps the low-speed mode and the dump is still written, while a change that was begun and not confirmed (HCS.UPMCRS not local) refuses the device. One request at a time goes through slot 0 with task tag 0 and no interrupt, completion read from the doorbell: NOP, fDeviceInit set and polled until clear within the reset bound, the unit descriptor (enabled, not write-protected, block size and count), TEST UNIT READY repeated up to three times while it answers CHECK CONDITION. Writes are WRITE(10), or WRITE(16) when the last block is past 32 bits, of at most 65,535 blocks, from a transfer buffer named by regions of 256 KiB (at most 192, kept in the descriptor page); the flush is SYNCHRONIZE CACHE(10) of the whole unit. A fatal interrupt status, a lost link, a re-initialised link (PA_INIT), a controller completion status other than success, a response of another kind, unit or tag, or silence within the bound end the use of the controller; a recovered link error is counted and acknowledged; a SCSI error fails only that request. Controllers whose link needs vendor register or PHY programming after a reset are not served.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 rule 3 names the boot device, and section 5.2's platform boots from NVMe or UFS 4.0; the spec says nothing of the link or the commands. A reset leaves a UniPro link in PWM gear 1, at which a memory dump of gigabytes would take hours, so staying there is the fallback and not the default. Gear 3 needs no ADAPT sequence and no equalisation, which gears 4 and 5 want and which are where controllers differ; the cap is the composition's because only it knows the platform's PHY. Refusing after an unconfirmed mode change is the only safe answer: neither end's mode is known. Single-doorbell mode is what a controller is in after reset and needs one page of list. The unit attention after reset is expected and says nothing about the medium, so it is retried and not reported. Tested against a model written from JESD223, JESD220 and UniPro in every `BootDevice` test of `KernelDump.swift` (each request failed, silenced and broken in turn) and the `ufs…` tests; benchmark `dumpCostIsOnePassOverMemoryAtAnySize`. Not yet run against a controller or QEMU's `ufs` device.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 457, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
