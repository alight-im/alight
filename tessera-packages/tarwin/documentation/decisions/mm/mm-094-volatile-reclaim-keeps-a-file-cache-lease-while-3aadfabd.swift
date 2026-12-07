import DocKit

/// DocKit conversion of `MM-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-094 — Volatile reclaim keeps a file-cache lease while any shared view holds a DMA pin on that lease.", path: "tarwin/decisions/mm/mm-094-volatile-reclaim-keeps-a-file-cache-lease-while-3aadfabd")
enum DecisionMM094VolatileReclaimKeepsAFileCache3AADFABD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Volatile reclaim keeps a file-cache lease while any shared view holds a DMA pin on that lease. Lease-pinned checks test for any pin without summing independent counters.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A shared view's pin owns the same pager frame as its backing object; releasing the lease before the last unpin could let the pager reuse a DMA-visible frame. A boolean scan also avoids overflow when several views hold pins.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 814, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
