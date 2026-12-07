import DocKit

/// DocKit conversion of `MM-148` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-148 — Volatile memory objects carry an intrusive doubly linked reclaim-class list in their fixed object records.", path: "tarwin/decisions/mm/mm-148-volatile-memory-objects-carry-an-intrusive-doubly-linked-dda5500c")
enum DecisionMM148VolatileMemoryObjectsCarryAnIntrusiveDDA5500C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Volatile memory objects carry an intrusive doubly linked reclaim-class list in their fixed object records. Marking volatile links only objects that currently own backing; materialization, backing restoration, commit and file-lease installation relink a volatile object when backing appears, while successful discard, decommit, shrinking, sealing, nonvolatile marking or finalization removes empty members. Reclaim and candidate scans consume only this list and publish object-visit counts as conformance evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.8/§13.10 require volatile purge ahead of compression and swap, while Tarwin's performance rule forbids every pressure step from scanning nonvolatile or empty object history. §8.2 forbids implicit allocation, so membership lives in caller-owned object records. Backing-aware transitions keep the list exact rather than turning repeated empty volatile objects into unbounded reclamation cost.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1237, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
