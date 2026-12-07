import DocKit

/// DocKit conversion of `EX-144` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-144 — Thread.setTlsBase answers InvalidArgument for a value that is neither zero nor inside…", path: "tarwin/decisions/ex/ex-144-thread-settlsbase-answers-invalidargument-for-a-value-that-4fad111f")
enum DecisionEX144ThreadSettlsbaseAnswersInvalidargumentForA4FAD111F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.setTlsBase` answers `InvalidArgument` for a value that is neither zero nor inside the user address range, and leaves the register unchanged. `ThreadControlContext.replaceTlsBase` carries the refusal; its default accepts every value.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        16-libtessera.md gives the call a `Result`. Writing a non-canonical address to the x64 FS base faults in the kernel, and no user thread pointer can lie outside the user range. The default keeps contexts that hold the value in memory unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 934, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
