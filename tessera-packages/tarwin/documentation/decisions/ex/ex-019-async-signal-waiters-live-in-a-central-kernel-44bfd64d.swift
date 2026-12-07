import DocKit

/// DocKit conversion of `EX-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-019 — Async signal waiters live in a central kernel registry keyed by KOID, not in the…", path: "tarwin/decisions/ex/ex-019-async-signal-waiters-live-in-a-central-kernel-44bfd64d")
enum DecisionEX019AsyncSignalWaitersLiveInA44BFD64D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Async signal waiters live in a central kernel registry keyed by KOID, not in the objects: one lazily-created FIFO of 8 waiters per object, slab-sized at boot. A signal change on an object with no registry entry is a no-op; entries auto-release when their last waiter completes and must be destroyed before the object header is recycled. A full per-object FIFO or a full slab is the limit error (33).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec makes Object.waitAsync universal but never says where waiter state lives; embedding storage in every object type would multiply object sizes for a feature most objects never use. Eight waiters per object mirrors the fixed-capacity style of every other kernel slab.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 701, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
