import DocKit

/// DocKit conversion of `IP-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-057 — The native kernel's channel objects are owned by TarwinIPCKernel (tarwin-ipc/kernel), a…", path: "tarwin/decisions/ip/ip-057-the-native-kernel-s-channel-objects-are-owned-c195cc20")
enum DecisionIP057TheNativeKernelSChannelObjectsC195CC20 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's channel objects are owned by `TarwinIPCKernel` (`tarwin-ipc/kernel`), a package of its own because the call context it joins depends on tarwin-ipc. `KernelChannelSpace` is a fixed pool in boot-supplied storage: one slot holds a channel's lock and bookkeeping, with the pair, its two headers and its two queues at the same index of parallel slabs; an end is found from its header address by arithmetic and from its koid through a chained index. `CallMachine.lastHandleClosed` and `CallMachine.destroy` only put the end on a chain of pending work under a leaf lock; `settle` carries the work out with no handle-table or channel lock held (shut the end's queues, drop unread handles, publish `PEER_CLOSED`), a bounded number per call (`KernelChannelContext.settleLimit`) with the rest left to the next call or the timer tick. A slot whose two ends are destroyed leaves the koid index and returns to the pool only after a grace period of the object space's read epoch, which the space drives itself (`reclaim`); `Channel.create` on an empty pool drives it once before reporting `OutOfMemory`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.1 defines channel behavior and section 9 object lifetime, but neither says where channel objects live, how a close that releases other channels is kept from recursing or retaking a held lock, or when a destroyed channel's storage may be reused while lock-free handle lookups can still see its headers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1787, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
