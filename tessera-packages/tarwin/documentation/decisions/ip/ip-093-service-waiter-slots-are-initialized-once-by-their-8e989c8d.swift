import DocKit

/// DocKit conversion of `IP-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-093 — Service-waiter slots are initialized once by their owner and reached only through IPCPinnedSlab.", path: "tarwin/decisions/ip/ip-093-service-waiter-slots-are-initialized-once-by-their-8e989c8d")
enum DecisionIP093ServiceWaiterSlotsAreInitializedOnce8E989C8D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Service-waiter slots are initialized once by their owner and reached only through `IPCPinnedSlab`. `ServiceWaiters` rewrites a position by ordinary assignment when a parked receiver enters or leaves the per-CPU registry; no position is dynamically initialized, manually overwritten as raw memory or deinitialized while the registry exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 16.4 requires a bounded registry of parked receivers for direct synchronous calls but does not choose the fixed-storage representation. Compiler-owned access keeps donation and receiver lookup within strict memory safety while preserving constant-cost hash-chain behavior. `ServiceWaiterTests` proves parking, adoption, direct donation, withdrawal, exact slot reuse and scale behavior over both the test scheduler and the production scheduler boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2909, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
