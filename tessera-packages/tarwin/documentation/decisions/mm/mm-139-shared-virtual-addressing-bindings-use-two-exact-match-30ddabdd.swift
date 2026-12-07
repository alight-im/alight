import DocKit

/// DocKit conversion of `MM-139` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-139 — Shared-virtual-addressing bindings use two exact-match chained hash indexes whose fixed…", path: "tarwin/decisions/mm/mm-139-shared-virtual-addressing-bindings-use-two-exact-match-30ddabdd")
enum DecisionMM139SharedVirtualAddressingBindingsUseTwo30DDABDD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shared-virtual-addressing bindings use two exact-match chained hash indexes whose fixed bucket-head storage lives in the binding slots themselves: one keyed by device/PASID for device fault lookup and one keyed by device/process for the one-binding-per-process check. Binding and unbinding use doubly linked chain removal plus an intrusive free list; kernel-controlled identities are avalanche-mixed before bucket selection. PASID zero is rejected because it names non-PASID traffic, never a process binding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.12 requires shared virtual addressing without specifying lookup storage, while Tarwin's performance rule forbids device fault servicing or binding setup cost proportional to unrelated bindings. §8.2 forbids implicit allocation, so fixed slots must carry both node links and bucket heads. Device, process and PASID identities are kernel-assigned rather than attacker-controlled byte strings, making mixed exact-match chains the smallest fixed-memory index consistent with the contract; PASID zero follows the never-allocated PASID policy already recorded for the platform.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1193, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
