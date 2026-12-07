import DocKit

/// DocKit conversion of `LT-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-009 — The time page and the power page are read through small readers (TimePage, PowerPage)…", path: "tarwin/decisions/lt/lt-009-the-time-page-and-the-power-page-are-865f343c")
enum DecisionLT009TheTimePageAndThePower865F343C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The time page and the power page are read through small readers (`TimePage`, `PowerPage`) that take the mapped page and, for time, an injected hardware counter; a read that cannot be made consistent (writer in progress after the bounded retries of PW-003, an out-of-range field) answers nothing and the caller falls back to the system call.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §10.4 and §17 require these reads to need no system call; the counter instruction differs per instruction set and belongs to the entry layer. A torn or out-of-range record must never reach an application.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2181, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
