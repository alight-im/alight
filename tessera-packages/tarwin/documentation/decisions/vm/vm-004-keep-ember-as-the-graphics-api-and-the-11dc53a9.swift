import DocKit

/// DocKit conversion of `VM-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-004 — Keep Ember as the graphics API and the paravirtual surface profile as the device…", path: "tarwin/decisions/vm/vm-004-keep-ember-as-the-graphics-api-and-the-11dc53a9")
enum DecisionVM004KeepEmberAsTheGraphicsApi11DC53A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keep Ember as the graphics API and the paravirtual surface profile as the device contract; Metal is only one hosted rendering backend. TMS1/TMC1 presentation is a separate channel bound to a client, not a virtio-gpu extension. Release the surface only after GPU completion and compositor release; retain uncertain submissions until drained.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A guest ID is not host authority, and a finished blit does not mean the compositor has stopped reading.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 325, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
