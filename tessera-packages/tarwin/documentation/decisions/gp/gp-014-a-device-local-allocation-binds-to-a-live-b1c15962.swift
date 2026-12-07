import DocKit

/// DocKit conversion of `GP-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-014 — A device-local allocation binds to a live object header of kind TarwinKind.memory…", path: "tarwin/decisions/gp/gp-014-a-device-local-allocation-binds-to-a-live-b1c15962")
enum DecisionGP014ADeviceLocalAllocationBindsToB1C15962 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A device-local allocation binds to a live object header of kind `TarwinKind.memory` before use, and both sides of the allocation/aperture binding retain that nonzero koid until positive drain evidence unbinds them. Registration remains trusted aperture shape data; the memory owner must pass the exact object whose authoritative backing is that registered range. Exact binding, translation and queue validation compare object identity in addition to base and bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        GP-009 closed same-size range substitution but did not prove that the backing was a distinct Tarwin Memory object rather than only a registered aperture interval. The specification does not define a separate device-memory-object registry, so the memory owner supplies the authoritative object at binding; retaining its koid on both sides makes every later validation an exact composition check without adding scans, allocation or a second lifetime authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1287, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
