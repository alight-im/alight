import DocKit

/// DocKit conversion of `DV-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-022 — Application registry projection shows only family names the application may currently…", path: "tarwin/decisions/dv/dv-022-application-registry-projection-shows-only-family-names-78f18615")
enum DecisionDV022ApplicationRegistryProjectionShowsOnlyFamily78F18615 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Application registry projection shows only family names the application may currently connect to, and the union of properties those visible families publish to applications. Queries are matched only after projection, so unpublished properties and inaccessible families cannot be used as existence oracles. The publication lists belong to the normative family definitions and enter the manager as policy input; the projection mechanism never hard-codes them. Non-application family clients that are authorized for at least one family receive the unfiltered node record, while the system role receives the complete record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §5.4 requires application property filtering but does not define whether the family list itself is filtered, where publication policy lives, or when filtering applies to queries. Revealing inaccessible family endpoint names would contradict “applications see only nodes of the families they are entitled to use”; filtering both names and properties before matching is the narrowest safe reading. Keeping policy external avoids inventing per-family disclosure rules absent from DeviceKit.md.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1130, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
