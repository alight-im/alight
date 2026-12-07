import DocKit

/// DocKit conversion of `MM-221` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-221 — The native kernel's owner of Memory objects and of the Memory system calls is…", path: "tarwin/decisions/mm/mm-221-the-native-kernel-s-owner-of-memory-objects-6fd99ca4")
enum DecisionMM221TheNativeKernelSOwnerOf6FD99CA4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel's owner of Memory objects and of the Memory system calls is `TarwinMemoryKernel` (`tarwin-mm/memory-kernel`), a `MemoryCallContext` over the native call context (sections 13.3 and 13.8 are silent on how a kernel composes them). (a) `MemoryCallContext` is no longer class-bound and `memory` has a nonmutating setter, so a structure of pointers conforms in a kernel that allocates nothing. (b) One sleeping memory lock (`KCore.KernelMutex` over the machine's backend) is held around each Memory call; its holder enters again, so a page fault taken by a user copy inside a call can reach the memory state. One lock for all Memory calls is a scalability limit recorded here, not a requirement. (c) An address space is a slot of a fixed table, named by generation and slot in `ProcessCallState.initialMap`; its record storage comes from the composing kernel (`adoptAddressSpace`) and goes back through `MemoryCallMachine.addressSpaceReleased` once every mapping is unmapped. `releaseAddressSpace` only queues, so it can be called from `CallMachine.terminated`; the unmapping runs at the next Memory call under the lock, through the same accounting as `Memory.unmap` (`MemorySyncCalls.unmapEverything`). A stale name resolves to nothing. (d) `Memory.resize`'s question "is this range mapped anywhere" is answered from an index of (object, address space) pairs kept by two new context hooks, `mappingAdded` and `mappingRemoved`, and asks only the address spaces that map the object, never every process. A full index refuses the mapping with `QuotaExceeded`. (e) Closing the last handle queues the object's header; the binding is retired and the object destroyed at the next Memory call, and the header slot returns after a grace period of the handle readers. (f) Entitlements, placement entropy and file backing are machine boundaries (`MemoryCallMachine`); translations are decision MM-222.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 36.1 keeps the kernel free of a heap of class instances, so the call context has to be a value over pinned storage. Section 13.8 has a fault taken inside a Memory call's user copy reach the same mappings, which a lock that excluded its own holder would deadlock on. Section 11 ends a process from any context, where an address space's mappings cannot be walked, so the release only queues. AGENTS.md forbids an operation whose cost grows with the number of other things: asking every process whether it maps an object is one. Tests `tarwin-mm/memory-kernel/Tests/TarwinMemoryKernelTests/MemorySpaceTests.swift`, `MemorySpaceBenchmarkTests.swift` (16 against 16,384 live objects, 16 against 4,096 address spaces mapping one object, teardown of 64 against 16,384 mappings); `tarwin-mm/memory-kernel/check-embedded.sh`
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2665, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
