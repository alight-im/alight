import DocKit

/// DocKit conversion of `IP-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-094 — Observer-wait slots form one pinned slab subdivided into fixed sub-slabs by IPCPinnedSlab.slice.", path: "tarwin/decisions/ip/ip-094-observer-wait-slots-form-one-pinned-slab-subdivided-d828194c")
enum DecisionIP094ObserverWaitSlotsFormOnePinnedD828194C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Observer-wait slots form one pinned slab subdivided into fixed sub-slabs by `IPCPinnedSlab.slice`. `SignalRegistry` and `SignalObservers` then reach positions only through pinned-slab indexes and rewrite them by ordinary assignment; no wait-slot position is dynamically initialized, manually overwritten as raw memory or deinitialized while its registry or list exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 9.6 requires object observers for `Object.waitAsync` and section 16.3 uses those completions through ports, but neither chooses the fixed-storage representation. Sub-slabs keep one allocation-free registry slab while making every list's bounds compiler-visible. `SignalObserverTests` proves arming, delivery, cancellation and destruction behavior; `SignalRegistryTests` proves lookup, lazy vending, reuse and flat cost as unrelated live objects occupy the slab.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2910, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
