import DocKit

/// DocKit conversion of `PW-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-109 — §26.2 has the power service see \"who holds what\".", path: "tarwin/decisions/pw/pw-109-26-2-has-the-power-service-see-who-d7ff54cb")
enum DecisionPW109262HasThePowerServiceD7FF54CB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §26.2 has the power service see "who holds what". `WakeLocks.holders(after:limit:_:)` reads that view a page at a time: the locks holding power in acquisition order, starting after the lock a cursor names (zero starts at the oldest), answering the cursor of the next page, zero at the end. The cursor is the identifier of the last lock a page returned, resolved through the identifier's slot and generation and continued along the table's own list of power holders, so a page costs its own length and nothing for the locks before it or for the size of the table. A cursor whose lock stopped holding power (released, expired, revoked) has lost its place in the list and is refused (nil; `BadState` at the call): the reader starts again from zero. A lock released or acquired elsewhere in the list between two pages does not disturb the cursor; a full reading is therefore each lock that held power throughout it exactly once, and locks that came or went during it possibly. The spec does not say how the view is read.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 says who sees it and nothing of the shape. A snapshot of the whole table would be one copy that grows with the number of locks, made with the power state held; an offset cursor would walk to its place on every page.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        A numeric offset (rejected: each page walks from the head). A cursor that survives the release of its own lock by keeping released slots linked (rejected: unbounded retention for a reader that may never return). Skipping forward from a stale cursor to the next live slot (rejected: slot order is not acquisition order, so locks would be listed twice or missed silently).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1893, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
