import DocKit

/// DocKit conversion of `GP-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-060 — Section 22 has a driver describe device-local memory, map it into clients, attribute…", path: "tarwin/decisions/gp/gp-060-section-22-has-a-driver-describe-device-local-bb6800fa")
enum DecisionGP060Section22HasADriverDescribeBB6800FA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 22 has a driver describe device-local memory, map it into clients, attribute it, and signal fences whose value lives "in memory visible to CPUs and devices", and section 22.4 has fence waits lend QoS to "the driver's completion handling threads"; the call index held only `Fence.wait`, `Fence.signal` and `MmioRange.grantDoorbell` for the section, so no program could make a fence, name a completion thread or describe device-local memory (spec-audit open question 17). Six train-private calls in a bank of their own, `0x10500` (`tarwin-syscall/extensions.txt`), number the operations the kernel already had: `Fence.create(slot, memory, offset, initial)` answers the fence's handle (GP-049, GP-051); `DeviceSlot.setCompletionThread(slot, register)` registers or removes the calling thread (GP-051); `MmioRange.describeMemory(range, client, offset, bytes)` answers the memory's name; `MmioRange.releaseMemory(range, memory)`; `MmioRange.mapMemory(range, memory, client, writable)` answers the address and the mapping's name; `MmioRange.unmapMemory(range, mapping)` (GP-054). All words are in registers. A word that carries a yes or a no (`register`, `writable`) is 1 or 0 and any other value is `InvalidArgument` with nothing changed, so the other bits stay free for a later meaning. The providers are `FenceDriverCalls` and `DeviceMemoryCalls` (`tarwin-gpu/Sources/TarwinGPU/DriverCalls.swift`), which decode and leave every check of authority to `KernelGpuFenceContext` and `KernelGpuMemoryContext`; a kernel registers them beside `FenceCalls`. A new bank rather than more names in `0x10100`: numbers within a bank follow the names' order, so adding there would renumber the DeviceKit calls a train has already shipped to its drivers. LibTessera's native backend has the six as `fenceCreate`, `deviceSlotSetCompletionThread`, `mmioRangeDescribeMemory`, `mmioRangeReleaseMemory`, `mmioRangeMapMemory` and `mmioRangeUnmapMemory`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        22.1, 22.2, 22.4
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2672, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
