import DocKit

/// DocKit conversion of `AH-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-026 — Device memory on the hosted machine (DeviceMemory.swift) is a device model behind a…", path: "tarwin/decisions/ah/ah-026-device-memory-on-the-hosted-machine-devicememory-swift-21df9598")
enum DecisionAH026DeviceMemoryOnTheHostedMachine21DF9598 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device memory on the hosted machine (`DeviceMemory.swift`) is a device model behind a range of kernel address space, not host memory: `mapDeviceMemory` gives a `HostedDeviceRegisters` object a range in a region of fixed, equal slots above `deviceMemoryBase`, and `mmioLoad`/`mmioStore` are the only way to it. An access is one call into the model of exactly its width (1, 2, 4 or 8 bytes), naturally aligned and wholly inside the range; anything else is refused with the device untouched, as is any access after `unmapDeviceMemory`. A freed slot is the last one reused and a mapping's identity is never reused, so a stale address or handle does not reach the next device mapped. The `.device` attribute delivers every access at once, in the order the CPU made it; `.writeCombining` may hold stores back and delivers them in order when its buffer fills, at `mmioOrder` on the storing thread, at a load from the mapping, or at unmap. The ranges are kernel data addresses only: nothing executes from them and no `HostedAddressSpace` can map them. The machine does not serialize concurrent accesses by different CPUs to one device.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 19.3 names the attributes of a register mapping (device memory or write-combining, never executable) and the kernel packages above reach registers through an architecture port, but a host process has no device behind an address. A model reached through checked accessors lets a driver-facing package run its register sequences in a host test and lets the test see exactly what the device saw, in what order and at what width, which host memory behind a pointer could not show. Fixed slots make the address-to-mapping step one index, so an access costs the same with one mapping or every mapping in use (measured flat in `HostedMachineBenchmarks`). Device-nGnRE and uncached memory guarantee per-access delivery in program order, write-combining guarantees only order at a barrier; modelling the held-back stores is what lets a test catch a driver that forgets the barrier. Hardware does not arbitrate two CPUs writing one register either.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2034, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
