import DocKit

/// DocKit conversion of `LT-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-047 — SystemInfoPage is the shared read-only page behind System.info: the five machine-wide…", path: "tarwin/decisions/lt/lt-047-systeminfopage-is-the-shared-read-only-page-behind-6d2d5d37")
enum DecisionLT047SysteminfopageIsTheSharedReadOnly6D2D5D37 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `SystemInfoPage` is the shared read-only page behind `System.info`: the five machine-wide topics lie in topic order exactly as the kernel's `PublishedSystemInfo` writes them, followed by the calling process's Session record. The page is the LibTessera shared page immediately after the generation page in the user range's top region, must be one aligned 4 KiB or 16 KiB page, and every topic copy is bounded by the fixed record size. A wrong version, unknown topic or short output is refused before anything is written.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera section 20.3 requires the records to be read from a system-maintained shared page but does not define the page's layout or where Appendix A.2 places it. Putting machine-wide topics in the same order the kernel publishes them lets one publication serve the system call and every process, while appending Session per process keeps caller identity out of a page shared with other processes. Fixed bounded copies preserve the no-allocation Embedded Swift profile and make even refusal behavior local rather than a trap.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2219, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
