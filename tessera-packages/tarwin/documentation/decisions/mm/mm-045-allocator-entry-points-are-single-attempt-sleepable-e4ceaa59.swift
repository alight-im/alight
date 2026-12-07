import DocKit

/// DocKit conversion of `MM-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-045 — Allocator entry points are single-attempt.", path: "tarwin/decisions/mm/mm-045-allocator-entry-points-are-single-attempt-sleepable-e4ceaa59")
enum DecisionMM045AllocatorEntryPointsAreSingleAttemptE4CEAA59 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Allocator entry points are single-attempt. Sleepable waiting is caller-composed retry around separate attempts: the caller reclaims or waits outside allocator ownership, then allocates again. `AnyContext` is exactly one attempt with no retry; the context parameter remains part of the entry contract.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.5 requires Sleepable allocation to wait for reclamation, but a synchronous reclaim closure inside the allocation call can never mutate the same backing — exclusive ownership of the heap spans the whole call, so the closure is unusable for its only purpose. Composing the wait as retry outside allocator ownership is the only sound shape and matches production behavior, where the allocating thread sleeps while other threads reclaim.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 636, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
