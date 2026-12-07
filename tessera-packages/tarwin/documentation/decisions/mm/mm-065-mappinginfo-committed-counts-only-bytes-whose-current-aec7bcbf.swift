import DocKit

/// DocKit conversion of `MM-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-065 — MappingInfo.committed counts only bytes whose current backing is a resident physical…", path: "tarwin/decisions/mm/mm-065-mappinginfo-committed-counts-only-bytes-whose-current-aec7bcbf")
enum DecisionMM065MappinginfoCommittedCountsOnlyBytesWhoseAEC7BCBF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `MappingInfo.committed` counts only bytes whose current backing is a resident physical frame: resident exclusive or copy-on-write frames and pager leases count, while demand-zero holes, file holes, compressed blocks and swap slots do not. `Memory.protect` rejects Write|Execute as NotEntitled under the same rule as `Memory.map`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera defines committed as bytes currently backed by physical pages. Compressed and swapped content is recoverable backing but is not a resident frame; file holes likewise belong to storage until the pager pins a lease. The W|X rule is object-independent, so protect cannot map it differently merely because it names an address range.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 729, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
