import DocKit

/// DocKit conversion of `OB-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-064 — The polled writer drives the boot device through a work area: whole 4 KiB pages…", path: "tarwin/decisions/ob/ob-064-the-polled-writer-drives-the-boot-device-through-4f2be41e")
enum DecisionOB064ThePolledWriterDrivesTheBoot4F2BE41E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The polled writer drives the boot device through a work area: whole 4 KiB pages reserved and mapped for the boot device at boot, known by kernel address and bus address (`PolledWorkArea`). Queues, request headers and the transfer buffer live there, memory is copied through the transfer buffer, and the device is never given the address of dumped memory. Registers are reached through `PolledDeviceAccess` (load, store, stall), which the composition implements; the dump partition is a block range the composition supplies (`DumpPartition`), checked against the device's size at bring-up. Every wait is bounded by `PolledLimits`; a device that stops answering or reports itself broken is not driven again. The checksum's slicing tables take the last 8 KiB of the transfer buffer when it is at least four times that, otherwise the checksum runs a byte a step.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        At a panic nothing may be allocated, no IOMMU mapping may be changed and no interrupt is taken. A device given bus addresses of arbitrary memory would need mappings for all of it; copying costs one pass and keeps the device confined to pages it could already reach. Finding the partition (GPT) belongs to boot, not to the panic path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 454, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
