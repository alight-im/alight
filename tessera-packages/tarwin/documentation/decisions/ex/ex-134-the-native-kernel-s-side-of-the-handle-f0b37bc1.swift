import DocKit

/// DocKit conversion of `EX-134` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-134 — The native kernel's side of the handle, event, Object.wait and Sync calls is the module…", path: "tarwin/decisions/ex/ex-134-the-native-kernel-s-side-of-the-handle-f0b37bc1")
enum DecisionEX134TheNativeKernelSSideOfF0B37BC1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's side of the handle, event, `Object.wait` and `Sync` calls is the module `TarwinCallKernel` in the providers package. `KernelCallContext` conforms to `HandleCallContext`, `EventNamespace`, `WaitCallContext` (and so `WaitQueueContext`) and `ObjectWaitParkContext` (and so `ObjectWaitContext`); `KernelRetirement` is its `HandleRetirement`. It works on `KernelObjectSpace`, pinned storage the composing kernel supplies once: the read epoch, the two wait tables, a pool of Event and EventPair records recycled only through the read epoch and found by koid through an index, and one wait pin per thread slot. What it needs from the rest of the kernel is one protocol, `CallMachine`: the unprivileged accessors, the user range, the CPU and thread slots, the pinned wait word, the clock, the scheduler's `schedule` and `park`, and the owners of objects of other packages (`destroy`, `lastHandleClosed`, `invalidated`, `signalsChanged`). Lock order, outermost first: a process's handle-table lock, an event's lock, a wait table's bucket lock, the space's own gates. Closing a handle name completes with `Cancelled` every `Object.wait` sleeping through that name in that process, found through an index on (process, name); a wait through another name of the same object is not disturbed. The reference a sleeping wait holds on its object is released by the woken thread in `park`, never in the wake callback. An exhausted event pool is `OutOfMemory`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 1.4 rule 3 does not count a provider that ends at a protocol with nothing behind it, and before this only the hosted kernel and tests conformed to these contexts. The module depends on the provider modules, so it cannot live in `tarwin-object` or `tarwin-sync` (which the providers import); it adds no package. One machine protocol makes composing a kernel a matter of supplying one type, and keeps the scheduler, address-space and architecture packages out of the system-call layer's dependencies (section 36.1). Section 9.1 requires that losing an object cancels in-flight operations; a process that closes the handle it waits through has, for that wait, lost the object, and the hosted kernel already behaves so. Releasing the pin in the wake callback would run an event's destruction under the lock of the event whose signal caused the wake. The pool's storage is kernel memory the composition sized, so running out of it is running out of memory, not a per-job limit (which section 32 states separately).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 924, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
