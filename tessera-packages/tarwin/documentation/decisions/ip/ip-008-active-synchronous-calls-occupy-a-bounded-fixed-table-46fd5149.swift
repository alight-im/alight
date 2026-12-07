import DocKit

/// DocKit conversion of `IP-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-008 — Active synchronous calls occupy a bounded fixed table by Service object, transaction and transport endpoint.", path: "tarwin/decisions/ip/ip-008-active-synchronous-calls-occupy-a-bounded-fixed-table-46fd5149")
enum DecisionIP008ActiveSynchronousCallsOccupyABounded46FD5149 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Active synchronous calls occupy a bounded fixed table by Service object, transaction and transport endpoint. Capacity and transaction uniqueness are reserved before the direct switch is attempted, using a move-only reservation token; only a successful donation is installed. The table consumes exactly one live operation for a reply, deadline expiry, transport peer close or server-thread exit, returning victims one at a time so completion/wake code needs no allocation. A malformed reply leaves the live donation owned for correction, deadline or cancellation rather than publishing partial state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.5 requires deadlines and peer death to cancel pending synchronous calls and late replies to be discarded, but does not define where outstanding direct donations live. Because a donation token is unique and noncopyable, inserting it before capacity is proven could strand it on failure. Reservation-before-switch preserves the no-allocation bounded-kernel design and makes exactly-once cancellation the table's sole ownership invariant.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 684, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
