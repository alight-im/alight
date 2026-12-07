import DocKit

/// DocKit conversion of `IP-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-060 — Ring-backed ports of the native kernel are created through…", path: "tarwin/decisions/ip/ip-060-ring-backed-ports-of-the-native-kernel-are-d62563c6")
enum DecisionIP060RingBackedPortsOfTheNativeD62563C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ring-backed ports of the native kernel are created through `KernelPortContext.createRingPort` and entered through its `PortEnterCaller` conformance, with the owners of what tarwin-ipc does not implement behind three requirements of `PortCallMachine`: `pinPortRing` (the Memory object owner commits, pins and kernel-maps the range and answers with its bytes and a pin), `unpinPortRing`, and `ringBackend` (the operations a submission ring carries, as a copyable `PortRingBackend` made for one turn; `CorePortRingWork` is copyable when its backend is). The Memory handle named by `Port.create` needs Read and Write, checked after its type; the kernel holds no reference to the Memory object beyond the call, so the pin is what keeps the pages. The range is pinned before any lock is taken; the pin belongs to the port from the moment it has a pool slot and is returned by `KernelPortSpace.settle` when it carries out the port's destruction, after the queue is shut and outside every lock. A creation that fails after pinning is undone by that same path. A range already pinned for a port is refused by the Memory owner.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.5 rule 1 puts the rings "in a Memory object shared between the process and the kernel" and names no rights; the kernel reads submissions and writes completions, which are the Read and Write rights of section 9.4. Pinning can commit pages and sleep, so it cannot happen under the handle-table or port spin locks. Returning the pin only at destruction, in one place, means no turn, flush or post can reach a ring whose memory was released, and a failed creation needs no second undo path. The backend is the machine's because the signal registry, timers, channels, files and network belong to other packages and the composition is the only place that holds them all. IP-058 left this open until the call kernel had a Memory owner; the boundary is defined here instead of waiting for it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1790, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
