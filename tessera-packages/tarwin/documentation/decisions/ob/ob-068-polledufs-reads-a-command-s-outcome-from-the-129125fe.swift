import DocKit

/// DocKit conversion of `OB-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-068 — PolledUfs reads a command's outcome from the SCSI status of the response, and from the…", path: "tarwin/decisions/ob/ob-068-polledufs-reads-a-command-s-outcome-from-the-129125fe")
enum DecisionOB068PolledufsReadsACommandSOutcome129125FE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PolledUfs` reads a command's outcome from the SCSI status of the response, and from the response code only when the status claims success: a response that reports a target failure with a status other than GOOD is that status (CHECK CONDITION for the unit attention after a reset, which bring-up retries), a target failure with status GOOD is a failure, and a transfer the device calls short or long is a failure whatever the status. The writers are run on a target by the conformance guest's `trace.debug-dump` case (`conformance/check-dump-guest.sh`): on the aarch64, x64 and rv64 QEMU machines the guest composes `PolledNvme`, `PolledVirtioBlock` and `PolledUfs` over the machine's own PCI devices (register access through the guest's volatile accessors, delays on the Boot clock, a work area between guard pages, bus address equal to physical address), dumps three ranges of memory filled from a seed, and the host test `guestDumpsOnQemuDevicesHoldTheMemoryTheGuestDumped` reads the disk images QEMU wrote, verifies each dump, compares every payload byte with the regenerated memory and requires every byte outside the dump to be untouched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The UFS standard (JESD220) has a device set the response code to target failure whenever the command did not end GOOD; the first writer treated any target failure as fatal, so the unit attention every unit raises after the writer's own reset failed bring-up on QEMU's device (the model answered it with a success code, which no device does). The writers have no read path, by design (OB-064), so what reached the disk can only be judged from outside the machine. QEMU's UFS model answers no DME attribute read, so there the link stays in the low-speed mode a reset leaves and the dump is still written, as OB-067 has it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 458, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
