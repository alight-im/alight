import DocKit

/// DocKit conversion of `GP-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-020 — Ember resource sharing uses separate fixed export and imported-alias registries with…", path: "tarwin/decisions/gp/gp-020-ember-resource-sharing-uses-separate-fixed-export-and-8097fb23")
enum DecisionGP020EmberResourceSharingUsesSeparateFixed8097FB23 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ember resource sharing uses separate fixed export and imported-alias registries with upper-nibble ticket tags (`0xe` and `0xb`), 48-bit generations and 12-bit slot indexes. Export requires the source object's sharing usage, composes the live charged allocation and copies its exact shape, backing identity, device epoch and operation ceiling. Import is only a narrowing of exported usage and source operation rights, repeats the recipient's live entitlement query, and copies the shape into an independent alias so closing the export stops new imports without revoking admitted aliases. The export records the allocation's kernel charge owner rather than the immediate exporter's process, so rights-narrowing re-export through an alias cannot launder or duplicate the charge. Same-device sharing is the initial composition; cross-device export fails rather than inventing coherence or translation semantics.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md sections 3, 7 and 28 require explicit-rights export/import, alias-shared single charging and kernel-or-registry lifetime resolution, but do not specify the registry representation or cross-device behavior. Independent copied aliases preserve the rule that closing one client reference does not revoke another process's live object, while generation tickets prevent stale numerical IDs from becoming authority. Direct-index slots and intrusive free lists keep import, proof and removal cost independent of sharing history. Restricting the first composition to the same device is fail-closed because the exact Memory/DmaBuffer/IOMMU-domain or aperture composition already proves one device epoch; the specification provides no weaker cross-device coherence contract to emulate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1293, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
