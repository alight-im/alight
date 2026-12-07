import DocKit

/// DocKit conversion of `ST-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-011 — TRFS namespace write, resize and clone take the composing system's maximum file size as…", path: "tarwin/decisions/st/st-011-trfs-namespace-write-resize-and-clone-take-the-f91ba7f7")
enum DecisionST011TrfsNamespaceWriteResizeAndCloneF91BA7F7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS namespace write, resize and clone take the composing system's maximum file size as an explicit capability-bound input. A positional write whose concatenated end would exceed the limit fails OutOfRange before any page publication; resize and clone likewise publish nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera names OutOfRange beyond Limits.maxFileSize but Tarwin does not fix one numeric file-size limit for every device class. Making the limit an explicit composition input preserves the enforcement boundary without inventing a global constant. Although short writes are legal at media/API level, an operation already known to cross the hard limit has a specified error and cannot usefully commit a prefix that the caller did not independently request.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1369, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
