import DocKit

/// DocKit conversion of `LT-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-049 — Time.read(clock:page:) never falls back to the kernel for Monotonic, Boottime or…", path: "tarwin/decisions/lt/lt-049-time-read-clock-page-never-falls-back-to-bf22fc42")
enum DecisionLT049TimeReadClockPageNeverFallsBF22FC42 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Time.read(clock:page:)` never falls back to the kernel for `Monotonic`, `Boottime` or `Realtime`: it returns the page's value, and when the page cannot answer it throws `BadState` locally. `ProcessCpu` and `ThreadCpu` are not on the page and still enter the kernel. This supersedes the time half of LT-009.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 17.1 says LibTessera computes the three page clocks from the time page without a system call, so an unavailable or transiently unreadable page is not a reason to trap. EX-014 already makes an unavailable clock `BadState`; asking the kernel after the page has answered nil would repeat that state, not produce a time. CPU clocks are per-thread or per-process accounting rather than page clocks, so section 17.1 does not promise them a syscall-free path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2221, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
