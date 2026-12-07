import DocKit

/// DocKit conversion of `LT-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-006 — Paths are checked in LibTessera before entering the kernel (relative, no empty, . or ..…", path: "tarwin/decisions/lt/lt-006-paths-are-checked-in-libtessera-before-entering-the-a7af9c62")
enum DecisionLT006PathsAreCheckedInLibtesseraBeforeA7AF9C62 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Paths are checked in LibTessera before entering the kernel (relative, no empty, `.` or `..` component, no NUL or control byte, component and path length limits), failing with InvalidPath or NameTooLong and the offending byte offset in the detail word. The kernel still checks.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The failure is the same one the kernel would report, without the trap; the offset makes the error explainable. The kernel check stays the enforcement, so nothing relies on the library.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2178, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
