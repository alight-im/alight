import DocKit

/// DocKit conversion of `LT-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-027 — virtualMachineDirtyLog takes the whole range and the caller's bitmap, checks them…", path: "tarwin/decisions/lt/lt-027-virtualmachinedirtylog-takes-the-whole-range-and-the-bf1d7eca")
enum DecisionLT027VirtualmachinedirtylogTakesTheWholeRangeAndBF1D7ECA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `virtualMachineDirtyLog` takes the whole range and the caller's bitmap, checks them before the first entry (range page-aligned and non-empty, page size a power of two, bitmap exactly one bit per page rounded up to a word) and reads the range in pieces of the 64 words one call may return (HV-015), each written by the kernel straight into its place in the bitmap. Reading a piece clears it in the kernel, so when a later piece fails the form with `completedWords` tells how many leading words hold bits already consumed; they are valid and must be acted on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        HV-015 leaves chunking to LibTessera. No copy and no allocation: cost per page is the same for 16 MiB and 64 GiB of guest memory (benchmark). Reporting progress is the only way a migration does not lose dirty pages to a failure half-way.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2199, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
