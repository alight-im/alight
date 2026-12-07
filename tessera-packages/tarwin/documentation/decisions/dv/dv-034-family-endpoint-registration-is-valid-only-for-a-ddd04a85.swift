import DocKit

/// DocKit conversion of `DV-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-034 — Family endpoint registration is valid only for a nonempty family in the targeted Driver…", path: "tarwin/decisions/dv/dv-034-family-endpoint-registration-is-valid-only-for-a-ddd04a85")
enum DecisionDV034FamilyEndpointRegistrationIsValidOnlyDDD04A85 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Family endpoint registration is valid only for a nonempty family in the targeted Driver API catalog, on a node the requesting driver either is bound to or itself published, only when the node is not removed, the driver entry declared the family in `offers`, and no endpoint for that node/family pair already exists. Validation is fail-closed in the order shape, ownership, removal, catalog, manifest, duplicate; `offers` is the matched driver entry's set, never a package-wide union.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §§4.3 and 9.1 say drivers register family endpoints for nodes they publish but do not define exact registration authority, duplicate handling, or whether manifest families are per driver or per package. Binding covers hardware nodes while publication covers logical children, so exactly those two ownership forms implement the architecture without allowing foreign nodes. Per-entry `offers` is the narrowest reading of the manifest table and prevents one driver entry from widening another entry's sandbox.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1142, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
