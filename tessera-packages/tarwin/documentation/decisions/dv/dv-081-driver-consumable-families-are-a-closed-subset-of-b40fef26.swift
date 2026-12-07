import DocKit

/// DocKit conversion of `DV-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-081 — Driver-consumable families are a closed subset of the catalog derived from §18.4…", path: "tarwin/decisions/dv/dv-081-driver-consumable-families-are-a-closed-subset-of-b40fef26")
enum DecisionDV081DriverConsumableFamiliesAreAClosedB40FEF26 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driver-consumable families are a closed subset of the catalog derived from §18.4: bus/platform families and `UsbDevice` may be consumed by drivers; kernel-backed, system-service, Ember-mediated, application-only and unknown families may not. Package validation rejects such a family in `uses` rather than granting impossible authority. `DriverContext.connect` additionally requires the exact driver entry's declared use, an exact launch endpoint grant for the consumer node and family, a live target node and an already registered target endpoint. Consumer authority is evaluated before target lookup, and provider-plane or family-specific session suitability remains above this admission boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.1 grants endpoints of the families a driver uses and §9.1 provides `connect`, while §18.4 separately defines which principals may reach each family. The specification does not say whether an impossible `uses` declaration is merely inert or malformed. Rejecting it at package validation follows least authority and prevents a signed manifest from carrying privileges no driver may exercise. Checking both the manifest declaration and exact launch grant at connect time closes the gap between package shape, per-node shared-process authority and endpoint existence; withholding target lookup until after those checks avoids turning connection errors into a registry oracle.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1805, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
