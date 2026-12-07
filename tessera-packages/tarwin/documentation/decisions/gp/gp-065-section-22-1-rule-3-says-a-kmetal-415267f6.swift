import DocKit

/// DocKit conversion of `GP-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-065 — Section 22.1 rule 3 says \"a KMetal allocation's GPU address comes from the driver's…", path: "tarwin/decisions/gp/gp-065-section-22-1-rule-3-says-a-kmetal-415267f6")
enum DecisionGP065Section221Rule3Says415267F6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 22.1 rule 3 says "a KMetal allocation's GPU address comes from the driver's allocator" and section 13.9 has the kernel place each GPU address space, but neither says how a driver's allocator is built or what it promises. The driver contract's core (`tarwin-gpu/kmetal-driver`) gains `KMetalAddressAllocator`: one driver-managed GPU address space of fixed base, size and granule (a power of two; every address and size is a multiple of it, so a free range holds a request exactly when it is long enough), over caller-owned `KMetalAddressSlot` records, one per live allocation. `allocate` answers the lowest free range that holds the request (lowest fit keeps a space's translation tables dense and makes placement a function of the space's state alone); two live allocations never share an address. `free` asks the driver once whether the device and its IOMMU hold no translation of the range any more and keeps the range allocated while they may (Ember.md section 8: hardware invalidation completes before a translation leaves the table), so an address is never reused under a stale translation. `allocation(holding:bytes:)` answers the one live allocation that holds a whole range and nothing for a range that is empty, wraps, crosses into a neighbor or touches a free address, which is the check Ember.md section 8 has a driver make of every address a command names. The live ranges form an AVL tree keyed by address with parent links; each record carries the free bytes below it and each subtree the largest such gap, so allocate, free, lookup and validation are logarithmic in the live allocations of the one space and nothing allocates or recurses (measured: free, allocate and validate together cost about the same with 4,096 and with 262,144 live allocations). On Tarwin the companion package `kmetal-driver/tarwin-address` gives `KMetalTarwinAddressSpace`: it takes the space's range from the kernel with `DeviceSlot.reserveAddresses` (GP-064) through LibTessera's native backend, runs the allocator over exactly that range, and gives the range back with `DeviceSlot.releaseAddresses` only once no allocation is live (`Busy` before), so a range the kernel may hand to another space holds no translation. A request no allocator could serve is refused before the kernel is asked. It is a package of its own so that the contract's core keeps no dependency on the kernel's call surface. Gap: no driver in the tree places its allocations through it yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2694, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
