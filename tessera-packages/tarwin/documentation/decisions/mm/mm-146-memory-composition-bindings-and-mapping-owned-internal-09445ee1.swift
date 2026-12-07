import DocKit

/// DocKit conversion of `MM-146` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-146 — Memory-composition bindings and mapping-owned internal objects use intrusive free…", path: "tarwin/decisions/mm/mm-146-memory-composition-bindings-and-mapping-owned-internal-09445ee1")
enum DecisionMM146MemoryCompositionBindingsAndMappingOwned09445EE1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory-composition bindings and mapping-owned internal objects use intrusive free lists, exact koid/object hash chains, active-record lists and zero-mapped-byte cleanup lists, with hash bucket heads stored in fixed records across state transitions. A fresh binding rejects a duplicate live object identity as well as a duplicate koid; handle generations are module-internal index key material. Retired-binding and internal-object destruction retry only records whose ownership is collectable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Memory map, unmap, create, close and file/private-rollback paths all resolve bindings or mapping-owned objects, so table scans would make those operations costlier as unrelated objects accumulate. §8.2 forbids implicit allocation, requiring the chains and lists to live in the caller-owned records. Exact object uniqueness preserves one-to-one koid backing ownership; cleanup membership is a state transition because zero-byte ownership cannot become mapped again.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1235, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
