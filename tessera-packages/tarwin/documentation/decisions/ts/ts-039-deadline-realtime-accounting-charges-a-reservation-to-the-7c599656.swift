import DocKit

/// DocKit conversion of `TS-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-039 — Deadline realtime accounting charges a reservation to the owning job and every ancestor…", path: "tarwin/decisions/ts/ts-039-deadline-realtime-accounting-charges-a-reservation-to-the-7c599656")
enum DecisionTS039DeadlineRealtimeAccountingChargesAReservation7C599656 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Deadline realtime accounting charges a reservation to the owning job and every ancestor as aggregate subtree use. Admission and replacement validate the whole chain before charging, release debits exactly the same chain, and migration does not change job accounting.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.1 makes job policy inherited as a ceiling and section 12.3 lets a job cap the total reservation of its processes. Charging only the leaf would let sibling child jobs multiply consumption beyond a parent ceiling, while charging on migration would double-count a reservation that did not change ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 865, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
