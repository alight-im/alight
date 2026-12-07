import DocKit

/// DocKit conversion of `TS-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-072 — Wait-propagation edges stay in stable caller-owned slots and are indexed by two…", path: "tarwin/decisions/ts/ts-072-wait-propagation-edges-stay-in-stable-caller-owned-623ba14c")
enum DecisionTS072WaitPropagationEdgesStayInStable623BA14C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Wait-propagation edges stay in stable caller-owned slots and are indexed by two exact-match chained hash tables: one keyed by waiter for begin/end/reclassification and one by owner for reverse donation. Kernel-owned thread IDs are avalanche-mixed; both caller-pinned index arrays must be power-of-two sized and at least the edge capacity, otherwise insertion fails closed. Active slots use an intrusive live list, while reverse-search queue marks remain scratch inside the edge records. This refines TS-010's one-edge-per-waiter representation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.2 and 12.5 put wait propagation on IPC, mutex, wait-on-address and port-completion paths but do not specify its index. The sorted compact array made every edge insertion or removal proportional to unrelated waiting threads, violating Tarwin's performance rule even though reverse queries were indexed. Thread identifiers are kernel-owned rather than attacker-chosen, so mixing plus load-factor-one chained exact-match tables gives bounded independent behavior without implicit allocation; stable slots avoid moving every index reference during hot mutations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1433, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
