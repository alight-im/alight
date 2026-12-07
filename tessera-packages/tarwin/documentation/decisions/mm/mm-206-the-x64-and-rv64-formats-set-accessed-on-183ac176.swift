import DocKit

/// DocKit conversion of `MM-206` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-206 — The x64 and rv64 formats set accessed on every leaf and dirty on every writable leaf.", path: "tarwin/decisions/mm/mm-206-the-x64-and-rv64-formats-set-accessed-on-183ac176")
enum DecisionMM206TheX64AndRv64FormatsSet183AC176 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 and rv64 formats set accessed on every leaf and dirty on every writable leaf. The memory manager does not read either bit from the tables.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A leaf is published by the fault that is the access, and a page published writable is already counted as written. An rv64 hart without hardware updating faults on a leaf with the bits clear (AR-063), and with them set no hardware update races a table store, so stores need no compare-and-swap. x64 dirty without write is the shadow-stack encoding and is never produced.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1715, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
