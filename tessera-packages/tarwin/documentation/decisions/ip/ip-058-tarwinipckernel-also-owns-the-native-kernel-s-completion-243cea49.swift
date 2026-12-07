import DocKit

/// DocKit conversion of `IP-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-058 — TarwinIPCKernel also owns the native kernel's completion ports: KernelPortSpace pools…", path: "tarwin/decisions/ip/ip-058-tarwinipckernel-also-owns-the-native-kernel-s-completion-243cea49")
enum DecisionIP058TarwinipckernelAlsoOwnsTheNativeKernel243CEA49 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinIPCKernel` also owns the native kernel's completion ports: `KernelPortSpace` pools them in boot storage exactly as IP-057 pools channels (header-address arithmetic, koid chained index, close and destruction only enqueued by the `CallMachine` hooks and carried out by `settle`, slot reuse after the object space's read epoch), and `KernelPortContext` is the port providers' namespace over the native call context. Nothing observes a port's end, so pending port closes are carried out by the next port call and the timer tick rather than by the closing call; `Port.create` on an empty pool settles and drives the epoch once before reporting `OutOfMemory`. A `Port.wait` sleeper is pinned to the name it waits through with the `Object.wait` pin, so closing the name ends the wait with `Cancelled`, and queues in the object wait table under the port's koid without a signal mask: each completion wakes exactly one sleeper, the longest waiting, and signal publication never takes one. A sleeper woken for a completion that then leaves without taking one (`PortWaitScheduler.passWake`) wakes the next. The owners of operations that complete on ports are reached through `PortCallMachine` (rearm and ring events, cancellation, disarming on close). Ring-backed `Port.create` stays `Unsupported` in this context until the call kernel has a Memory object owner to pin the ring through.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.3 and §9 do not say where port objects live, how many `Port.wait` sleepers one completion wakes, or what happens to a wake whose sleeper cannot use it; waking all would cost a worker pool one wake per thread per completion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1788, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
