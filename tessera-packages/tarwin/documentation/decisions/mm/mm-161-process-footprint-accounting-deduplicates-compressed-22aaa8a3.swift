import DocKit

/// DocKit conversion of `MM-161` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-161 — Process footprint accounting deduplicates compressed backing with a caller-owned exact identity hash set.", path: "tarwin/decisions/mm/mm-161-process-footprint-accounting-deduplicates-compressed-22aaa8a3")
enum DecisionMM161ProcessFootprintAccountingDeduplicatesCompressed22AAA8A3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Process footprint accounting deduplicates compressed backing with a caller-owned exact identity hash set. Slots carry payload, hash-chain, live-pass and free-list links; separate fixed bucket heads are caller storage. Every compressed reference in the active-mapping pass is inserted exactly by segment, serial and slot, and the set is cleared through only that pass's live insertion list after the pass, including after capacity failure. Capacity exhaustion fails the footprint query rather than publishing an undercount.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 requires compressed memory to enter a process footprint at compressed size, including clone-shared compressed blocks only once. Tarwin's performance rule forbids the query or its cleanup from scanning unrelated compressed history or the fixed capacity provisioned for a larger machine, and §8.2 forbids implicit allocation. Exact identity hashing is the narrowest representation because compressed block bytes are immutable and their segment/serial/slot tuple is already the ownership key.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1250, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
