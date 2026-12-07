import DocKit

/// DocKit conversion of `DV-159` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-159 — An SCMI pin-control description is the direct -pins children of the flattened…", path: "tarwin/decisions/dv/dv-159-an-scmi-pin-control-description-is-the-direct-d2e68b43")
enum DecisionDV159AnScmiPinControlDescriptionIsD2E68B43 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An SCMI pin-control description is the direct `-pins` children of the flattened device-tree node whose `reg` is protocol `0x19`. State pin, group and function names remain strings at this boundary and are resolved once at driver startup through indexed protocol resource names; disabled states are absent, duplicate state names and malformed properties are refusals, and generic electrical properties the PinControl family cannot represent refuse the whole state rather than being silently dropped. Empty boolean properties are active; pull-up and pull-down also admit numeric zero as inactive and one as active, larger strength-carrying values are unsupported, and a numeric `bias-disable` is malformed. Drive strength is canonical microamperes, and low-power state is the family's representable mode.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit leaves the pin-control binding's translation into the family to the driver. Applying only the representable half of a firmware-described state would configure electrical behaviour the platform did not describe, so unsupported properties must fail closed. String-to-number resolution is unavoidable because the SCMI protocol numbers resources and has no reverse lookup; indexing once keeps later state selection independent of resource count. Tests: `SCMITests.DescriptionTests` and scale evidence in `ScaleTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 95, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
