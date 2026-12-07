import DocKit

/// DocKit conversion of `HS-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-013 — The hosted rendering backend is Metal beneath Ember and the paravirtual surface profile.", path: "tarwin/decisions/hs/hs-013-the-hosted-rendering-backend-is-metal-beneath-ember-e3b1bd1f")
enum DecisionHS013TheHostedRenderingBackendIsMetalE3B1BD1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted rendering backend is Metal beneath Ember and the paravirtual surface profile. The hosted GPU driver is a DeviceKit driver process that owns an `MTLDevice`; GPU buffers are `IOSurface`s, fences are `MTLSharedEvent`s exported as Tarwin fences (Tarwin.md section 22). Each MosaicDisplay output is a `CAMetalLayer` in a Tessera.app window.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 561, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
