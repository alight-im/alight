import DocKit

/// DocKit conversion of `LT-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-059 — The positional file data methods are exported under the exact contract names fileReadAt…", path: "tarwin/decisions/lt/lt-059-the-positional-file-data-methods-are-exported-under-56ae0618")
enum DecisionLT059ThePositionalFileDataMethodsAre56AE0618 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The positional file data methods are exported under the exact contract names `fileReadAt` and `fileWriteAt`; the train-private call numbers remain `TarwinCall.fileRead` and `TarwinCall.fileWrite`, and no second user-facing spelling is exported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera.md section 23 says `File.read` and `File.write` are exported as `fileReadAt` and `fileWriteAt`, while Tarwin's generated train-private operation names are not part of that user contract. Keeping one exact spelling makes the surface auditable without renumbering kernel operations; `KernelCallTests` and the Namespace kernel tests exercise the exported names through the kernel decoders.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2841, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
