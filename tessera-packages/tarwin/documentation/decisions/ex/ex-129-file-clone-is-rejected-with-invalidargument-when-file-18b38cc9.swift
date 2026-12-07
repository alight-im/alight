import DocKit

/// DocKit conversion of `EX-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-129 — File.clone is rejected with InvalidArgument when file and source are the same handle…", path: "tarwin/decisions/ex/ex-129-file-clone-is-rejected-with-invalidargument-when-file-18b38cc9")
enum DecisionEX129FileCloneIsRejectedWithInvalidargument18B38CC9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `File.clone` is rejected with `InvalidArgument` when `file` and `source` are the same handle, before either handle is looked up; otherwise the destination is proved with `Write` and then the source with `Read`, and the file system decides the rest.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera states the rights and the `Unsupported` case but not self-cloning. Replacing a file's contents with its own shared blocks does nothing useful and would have the file system lock one file twice; refusing it at entry is the safe reading. Two different handles to one file reach the file system, which alone can tell.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 919, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
