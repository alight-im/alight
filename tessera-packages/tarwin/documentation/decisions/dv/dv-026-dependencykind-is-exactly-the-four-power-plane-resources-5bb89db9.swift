import DocKit

/// DocKit conversion of `DV-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-026 — DependencyKind is exactly the four power-plane resources section 5.3 names — power…", path: "tarwin/decisions/dv/dv-026-dependencykind-is-exactly-the-four-power-plane-resources-5bb89db9")
enum DecisionDV026DependencykindIsExactlyTheFourPower5BB89DB9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DependencyKind` is exactly the four power-plane resources section 5.3 names — power, clock, reset and interconnect. A driver may publish a child node only under a node it is itself bound to (never under a node it merely published but another driver serves), only with a nonempty diagnostic name and a nonempty bus-local address, and never under a removed parent. Only the publishing driver may unpublish, and unpublishing removes the child's whole provider-plane subtree through the section 8.7 removal path. `declareDependency` is valid only from the driver bound to the dependent node, only onto an existing target, and never when the target already depends on the dependent through any power-plane path. The registry stores the power-plane edge once without a kind label because every kind has the same suspend/resume ordering semantics section 5.3 defines.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §9.1 names `publish`, `unpublish` and `declareDependency` without defining their authority, and §5.3 names the dependency resources without enumerating `DependencyKind`. Binding is the only authority the registry records over a node (§8.1), so it is the narrowest basis for publication and dependency authority; subtree removal is forced because a node whose provider is gone cannot retain children, and a power-plane cycle would make the §16.3 suspend/resume ordering undefined.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1134, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
