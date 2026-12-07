import DocKit

/// DocKit conversion of `LT-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-008 — Arguments that can never succeed are refused before the trap with InvalidArgument: a…", path: "tarwin/decisions/lt/lt-008-arguments-that-can-never-succeed-are-refused-before-c7e0dd7c")
enum DecisionLT008ArgumentsThatCanNeverSucceedAreC7E0DD7C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Arguments that can never succeed are refused before the trap with InvalidArgument: a writable and executable mapping, a zero timer period, replace together with exchange on rename, an empty watch mask, an empty buffer list for file I/O, a startup tag a parent may not supply, dual-stack on IPv4, a stream with no buffers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Safest first: the kernel refuses the same requests; refusing early costs nothing and never widens what is accepted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2180, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
