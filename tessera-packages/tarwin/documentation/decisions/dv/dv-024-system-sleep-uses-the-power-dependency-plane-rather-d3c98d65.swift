import DocKit

/// DocKit conversion of `DV-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-024 — System sleep uses the power dependency plane rather than the provider plane.", path: "tarwin/decisions/dv/dv-024-system-sleep-uses-the-power-dependency-plane-rather-d3c98d65")
enum DecisionDV024SystemSleepUsesThePowerDependencyD3C98D65 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        System sleep uses the power dependency plane rather than the provider plane. The manager emits one deterministic topological order in which every dependent precedes each power provider it uses, and resumes in exactly reverse order. Wake events selected by the power service are armed immediately before that node suspends and disarmed immediately after that node resumes; wake entries for unknown or unregistered nodes are ignored.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §16.3 specifies power-plane order, reverse resume and leaving wake-capable devices armed, but does not define whether this is the provider or power graph, a deterministic order for unrelated nodes, or exactly when wake sources are armed and disarmed. The explicit power graph is the only graph named by the section; reverse-postorder topological ordering preserves every dependency while sorted identifiers make behavior reproducible, and adjacent arm/suspend plus resume/disarm is the narrowest interpretation of “leaving” a source armed for sleep without leaving wake enabled during normal running.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1132, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
