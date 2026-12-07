import DocKit

/// DocKit conversion of `IP-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-016 — ServiceWaiters indexes its fixed slots by both Service object koid and server-thread…", path: "tarwin/decisions/ip/ip-016-servicewaiters-indexes-its-fixed-slots-by-both-service-87943668")
enum DecisionIP016ServicewaitersIndexesItsFixedSlotsBy87943668 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `ServiceWaiters` indexes its fixed slots by both Service object koid and server-thread koid using split-mixed hash buckets embedded in the slot slab, with doubly linked bucket chains and a separate free list. Exact keys remain authoritative, failed registration does not consume a slot, and clearing a waiter unlinks both chains before reuse.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-007 fixes bounded per-CPU waiter storage but not its lookup representation. A slot-order scan would make every synchronous call more expensive as unrelated servers parked on the same CPU, violating the direct-switch requirement's no-scan cost shape; embedded chains bound lookup and withdrawal by the colliding bucket chain rather than the registry capacity, with no allocation or side table; kernel-issued sequential koids are mixed before bucketing so common registrations do not degenerate into a slot-order scan.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 692, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
