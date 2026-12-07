import DocKit

/// DocKit conversion of `DV-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-008 — A RegistryQuery matches a node when the node offers every listed family (all-of), holds…", path: "tarwin/decisions/dv/dv-008-a-registryquery-matches-a-node-when-the-node-d006e0a3")
enum DecisionDV008ARegistryqueryMatchesANodeWhenD006E0A3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A `RegistryQuery` matches a node when the node offers every listed family (all-of), holds every listed property with an equal value, and is in one of the listed states (any-of); an empty list in any position is unconstrained.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §5.4 gives the query shape without set semantics. All-of families and properties is the only reading under which a query can name a device capability precisely, while any-of states matches the filtering use of a state list.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1074, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
