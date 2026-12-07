import DocKit

/// DocKit conversion of `EX-166` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-166 — KernelTaskContext.proveResource(_:kind:need:) is the one check a privileged provider…", path: "tarwin/decisions/ex/ex-166-kerneltaskcontext-proveresource-kind-need-is-the-one-check-58115c0e")
enum DecisionEX166KerneltaskcontextProveresourceKindNeedIsThe58115C0E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelTaskContext.proveResource(_:kind:need:)` is the one check a privileged provider makes of a Resource handle (section 9.4): one handle lookup in the read epoch for kind Resource with `need` (default `Inspect`), then the sealed registry's identity comparison; it answers `invalidHandle`, `wrongType`, `accessDenied` or the resource's koid, and holds nothing afterwards. `Process.create`'s `Launch` check and the `Clock` calls use it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The object's identity is the authority (HT rows of tarwin-object); one implementation keeps every resource check the same.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 956, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
