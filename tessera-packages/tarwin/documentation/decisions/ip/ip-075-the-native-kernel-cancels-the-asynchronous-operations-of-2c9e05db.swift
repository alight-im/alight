import DocKit

/// DocKit conversion of `IP-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-075 — The native kernel cancels the asynchronous operations of a handle name that stopped…", path: "tarwin/decisions/ip/ip-075-the-native-kernel-cancels-the-asynchronous-operations-of-2c9e05db")
enum DecisionIP075TheNativeKernelCancelsTheAsynchronous2C9E05DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native kernel cancels the asynchronous operations of a handle name that stopped naming its object through an index the port space keeps: `KernelPortSpace` takes `portOwners` storage of one `PortOwnerEntry` per completion slot of its pool and chains each slot reserved through a name under its (process, name), filled from a journal of reservations `CompletionPort.takeNewOwner` hands out and the space drains before it releases a port's lock. `KernelPortSpace.invalidated(process:name:)`, which a machine calls from `CallMachine.invalidated`, only queues the name's entries; `settle` has each entry's port cancel what the name still has pending there (`CompletionPort.cancel(owner:)`) and reports each operation through the machine's `cancelOperation`, the path `Port.cancel` takes. An entry outlives its operation until the slot is reserved again or the port is destroyed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §9.1 has a close cancel the operations started through the name, and `CallMachine.invalidated` names only the process and the name, under that process's handle-table lock, where no port lock may be taken. Indexing in the port space, beside the completion slot every such operation reserves, covers observers, timers and other packages' operations without each backend keeping its own index, and storage parallel to the slots cannot be exhausted. Removing an entry when its operation ends would add the space's gate to every completion; a stale entry instead costs one later close a look at a port whose own owner chain answers that nothing is pending. `NameCloseBenchmarkTests` holds the cost equal at 16 and 16,384 operations armed through other names.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2536, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
