import DocKit

/// DocKit conversion of `MM-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-057 — UserAddressSpace range operations are atomic record transformations: unmapRange and…", path: "tarwin/decisions/mm/mm-057-useraddressspace-range-operations-are-atomic-record-ac4dff91")
enum DecisionMM057UseraddressspaceRangeOperationsAreAtomicRecordAC4DFF91 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        UserAddressSpace range operations are atomic record transformations: unmapRange and protectRange split partial edge mappings exactly once each (a straddler consumes two extra records, an edge mapping one), validate capacity and object state before any record changes, and never carry guards onto interior split boundaries. queryMapping/queryReservation expose extents without access filtering, and firstFit scans the lowest aligned gap skipping mapping guards and reservations with the randomization floor caller-supplied.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera requires partial unmap of a mapping to split it and protect ranges to retarget exactly, while the address-space records are the composition policy the arch layer translates from; an operation that fails midway would leave translations and records permanently inconsistent, so all validation precedes all mutation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 648, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
