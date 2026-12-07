import DocKit

/// DocKit conversion of `EX-193` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-193 — Object.waitAsync has one kernel provider: tarwin-ipc's WaitAsyncCalls over SignalCaller…", path: "tarwin/decisions/ex/ex-193-object-waitasync-has-one-kernel-provider-tarwin-ipc-bd9850ba")
enum DecisionEX193ObjectWaitasyncHasOneKernelProviderBD9850BA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Object.waitAsync` has one kernel provider: `tarwin-ipc`'s `WaitAsyncCalls` over `SignalCaller` and `KernelObserverContext`, the observer/port owner that reserves and delivers the completion. The legacy `ObjectWaitAsyncCalls` provider is removed from `TarwinObjectCalls`; a composition must not be offered two decoders for one train number.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §9.6 makes asynchronous object waits port completions, and `tarwin-ipc` owns the observer and port machinery. The older provider ended at a context with no production conformer, while composing both providers would hide the call as a duplicate; keeping one canonical decoder preserves the call's behavior and its type, rights, cancellation and observer-ordering semantics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 983, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
