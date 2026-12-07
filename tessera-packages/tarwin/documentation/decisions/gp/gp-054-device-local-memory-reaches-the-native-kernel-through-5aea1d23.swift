import DocKit

/// DocKit conversion of `GP-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-054 — Device-local memory reaches the native kernel through KernelDeviceMemorySpace and…", path: "tarwin/decisions/gp/gp-054-device-local-memory-reaches-the-native-kernel-through-5aea1d23")
enum DecisionGP054DeviceLocalMemoryReachesTheNative5AEA1D23 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-local memory reaches the native kernel through `KernelDeviceMemorySpace` and `KernelGpuMemoryContext` (`tarwin-gpu/gpu-kernel`), as four operations with no call number: describe, release, map and unmap. A driver describes a span of whole pages of one of its slot's apertures as one memory allocated for a client; the aperture must be one the enumeration marked as memory (`MmioAperture.frameBuffer`, a prefetchable BAR of a display or accelerator), never one of registers. Described spans never overlap, across all devices, so a byte of device memory is charged once. Describing charges the bytes to the client through `DeviceMemoryCallMachine.chargeDeviceMemory` and is refused whole when the footprint's owner refuses; the charge ends when the driver releases the memory, when the slot is torn down or when the charged process exits. A described memory is mapped whole into any process the driver names (the charged client or another, for a shared resource), read-only or writable, write-combining and never executable; a second mapping charges nothing. Memory and mappings are named by record index and generation, and a name serves only with the range it was made under. Released memory must have no mapping (Busy). The range handle needs `Map` and `Manage` and its slot must be held by the caller under a live lease; the `Process` handle needs no right (GP-050). Group teardown unmaps the group's mappings and then releases its memory from `revokeMaps`, which is not done until every unmapping is; a process's exit unmaps its mappings and ends its charges, and memory it was charged for stays described, takes no new mapping, and is the driver's to release. A refused footprint charge answers status 30 like any other memory exhaustion.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.1 rule 1 has the driver describe VRAM over the memory aperture and map it into clients and rule 2 charges it to the client, but the extensions bank numbers no call for either (open question 17), and nothing says the grain of a description, whether a shared mapping is charged twice, or what happens to memory whose client exits before the driver frees it. Refusing register apertures keeps section 19.3's rule that registers are shared only as doorbells. One charge per described byte makes the footprint equal the memory the device actually gave out. Keeping an exited client's memory described until the driver releases it stops the driver's allocator and the kernel from disagreeing about which bytes are free, while the dead process pays nothing. Unmapping before the teardown reports its mappings revoked is section 19.6 step 1.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2624, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
