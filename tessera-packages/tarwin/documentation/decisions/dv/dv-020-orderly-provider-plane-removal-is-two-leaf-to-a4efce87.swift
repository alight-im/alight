import DocKit

/// DocKit conversion of `DV-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-020 — Orderly provider-plane removal is two leaf-to-root phases: every prepareForRemoval in…", path: "tarwin/decisions/dv/dv-020-orderly-provider-plane-removal-is-two-leaf-to-a4efce87")
enum DecisionDV020OrderlyProviderPlaneRemovalIsTwoA4EFCE87 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Orderly provider-plane removal is two leaf-to-root phases: every `prepareForRemoval` in leaf-to-root order, then every `stop(.Removed)` in that same order. Surprise removal skips preparation and contains only leaf-to-root stops. Removal ordering is deterministic in ascending sibling identifier order, and an unknown root produces no steps.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.7 names the leaf-up direction and says preparation happens before stop, but does not say whether those operations interleave per node. Two complete phases are the narrow reading that never prepares or stops a provider while its children still depend on it. Deterministic sibling order is required for reproducible manager behavior; the specification assigns no meaning to removing a node absent from the registry.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1128, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
