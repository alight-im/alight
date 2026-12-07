import DocKit

/// DocKit conversion of `GP-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-006 — Ember user-mode queue validation is a composition proof, not a parser of writable ring bytes.", path: "tarwin/decisions/gp/gp-006-ember-user-mode-queue-validation-is-a-composition-92dc54ae")
enum DecisionGP006EmberUserModeQueueValidationIs92DC54AE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ember user-mode queue validation is a composition proof, not a parser of writable ring bytes. Geometry is registered out of band as 64…65,536 power-of-two 64- or 128-byte slots; submission and completion rings are validated separately against their exact bidirectional control-memory DMA access, charged allocation or CPU-visible aperture record, queue offset, context, process, device, live slot epoch and designated doorbell. Initial ring bytes are zeroed before publication; validation proof carries no ownership and no command authority.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 29.4 now defines the user-mode queue contract, while Tarwin.md section 22 requires charging, DMA isolation and doorbell restriction without defining how the pieces are bound. Separating composition validation from transport bytes preserves the rule that shared memory is evidence only after copying, while fixed geometry and exact object identities keep validation allocation-free and independent of unrelated objects or history; its doorbell lookup is logarithmic in designated pages.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1279, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
