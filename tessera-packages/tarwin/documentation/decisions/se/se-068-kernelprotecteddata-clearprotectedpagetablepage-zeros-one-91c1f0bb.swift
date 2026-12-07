import DocKit

/// DocKit conversion of `SE-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-068 — KernelProtectedData.clearProtectedPageTablePage zeros one region-local…", path: "tarwin/decisions/se/se-068-kernelprotecteddata-clearprotectedpagetablepage-zeros-one-91c1f0bb")
enum DecisionSE068KernelprotecteddataClearprotectedpagetablepageZerosOne91C1F0BB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelProtectedData.clearProtectedPageTablePage` zeros one region-local translation-table page through one masked, per-CPU alias open. The memory manager uses it only before publishing a table page to hardware; publication ordering remains memory management's, while the gate confines every store to the named protected page. Invalid indexes write nothing, and a close failure remains fatal exactly as for an entry write. Zero needs no target-role lookup because it is a non-present entry on every Tarwin architecture.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 25.2 makes translation tables protected data and section 25.2.1 requires every write to pass the gated writer. Initializing a table as hundreds of independent entry writes would serialize table creation on alias open/close without adding validation, and the repository performance rule forbids costs that grow with unrelated protected data. One gate for one page is still exact protection: the alias is page-granular, so no store in the operation can leave that table page. Tests: `KernelProtectedPageTableTests.testClearingOneTablePageZerosOnlyThatPageThroughOneGate`; benchmark: `KernelProtectedDataBenchmarks.testPageTableClearCostDoesNotGrowWithTheRegion`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2925, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
