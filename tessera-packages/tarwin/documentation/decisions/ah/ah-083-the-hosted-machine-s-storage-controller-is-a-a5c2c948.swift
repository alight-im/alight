import DocKit

/// DocKit conversion of `AH-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-083 — The hosted machine's storage controller is a PCI NVM Express 1.4 controller…", path: "tarwin/decisions/ah/ah-083-the-hosted-machine-s-storage-controller-is-a-a5c2c948")
enum DecisionAH083TheHostedMachineSStorageControllerA5C2C948 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted machine's storage controller is a PCI NVM Express 1.4 controller (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/NVMe.swift`): a `HostedNVMeController` register block (CAP with 64-entry contiguous queues, a doorbell stride of zero, NVM subsystem reset, the NVM command set, 4 KiB memory pages; version 1.4) behind BAR0 of an endpoint whose description `functionDescription` builds with one MSI-X vector per completion queue and an optional wired pin. Its submission and completion queues, identify data, command data and PRP lists move by DMA through a `HostedNVMeMemoryAccess` — the machine's IOMMU without another word — under the function's requester identity of the moment, so a write that no domain maps ends in a data-transfer-error completion with the unit's fault recorded. Namespaces are sparse backing stores of 4 KiB blocks: an unwritten or deallocated block reads as zeros and costs nothing. Commands execute in submission order for `executionTicks` on the machine counter, a completion is never visible before its data has moved, and doorbells beyond their queue are counted as stray. Completions carry the lap's phase bit, the command identifier, the submission head and the NVMe status field at NVMe 1.4's dword layout. Interrupts are one message per empty-to-non-empty completion-queue edge at the queue's own vector, with the wired pin driven at the disjunction while any interrupt-enabled queue is non-empty — the coalescing of real controllers. The controller resets, clearing every queue and keeping the medium, on `CC.EN` falling, the NVM subsystem reset write, or a PCI function reset through the description's `onReset`. Flush, forced-unit-access writes, write zeroes and dataset management deallocate are implemented; compare, write uncorrectable, reservations, fused operations and namespace management answer invalid opcode or field, as hardware that does not implement them does.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 makes NVMe 1.4 or UFS 4.0 storage mandatory hardware, and section 20.1 names the operations the block layer issues, but nothing on the host stood for the device: the storage driver of `drivers/nvme` could only be tested against QEMU or scripted transports. The model follows the same rule as the hosted PCI hierarchy (AH-054): the kernel's side is registers and memory behavior, never a table of answers. 4 KiB blocks are the format a boot device is formatted in and the hosted memory page; a dword-offset first PRP is honored because NVMe allows it and the driver uses it. Completion in submission order is one order hardware may produce; per-queue vectors and edge coalescing are what the MSI-X programming of section 18.2 item 3 expects a controller to do. `NVMeTests` covers enablement, identify through DMA, write-read round trips, PRP lists with an offset first page, write zeroes, deallocation, phase bits, out-of-range and invalid status values, data transfer errors with the unit's fault, subsystem reset keeping the medium, and command cost at 256 and 16 million blocks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2861, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
