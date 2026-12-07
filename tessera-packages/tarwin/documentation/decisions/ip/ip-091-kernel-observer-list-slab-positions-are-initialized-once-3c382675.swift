import DocKit

/// DocKit conversion of `IP-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-091 — Kernel observer-list slab positions are initialized once with empty noncopyable…", path: "tarwin/decisions/ip/ip-091-kernel-observer-list-slab-positions-are-initialized-once-3c382675")
enum DecisionIP091KernelObserverListSlabPositionsAre3C382675 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel observer-list slab positions are initialized once with empty noncopyable `SignalObservers` values and later rebound or emptied by assignment. The list's object pointer is optional internally so the empty value is total; every operation that evaluates signals resolves the bound object or traps if an owner used an unbound list. The observer space still initializes records, buckets and lists once at boot, but no observer-list position is dynamically initialized, overwritten while initialized or deinitialized while the space exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin requires fixed observer pools but does not choose the storage representation for a list whose object binding changes as pooled records are reused. Compiler-owned assignment makes destruction and replacement explicit under the record lock, while keeping the object optional inside the list avoids a sentinel object pointer that could be dereferenced. `ObserverSpaceTests` proves pooling, reuse, concurrent arming/signalling and object lifetime; `ObserverSpaceBenchmarkTests` shows constant cost at 16 and 16,384 observed objects.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2758, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
