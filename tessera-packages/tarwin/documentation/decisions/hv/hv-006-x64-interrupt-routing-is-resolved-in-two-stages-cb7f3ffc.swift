import DocKit

/// DocKit conversion of `HV-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-006 — x64 interrupt routing is resolved in two stages under the virtual interrupt-controller…", path: "tarwin/decisions/hv/hv-006-x64-interrupt-routing-is-resolved-in-two-stages-cb7f3ffc")
enum DecisionHV006X64InterruptRoutingIsResolvedInCB7F3FFC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 interrupt routing is resolved in two stages under the virtual interrupt-controller lock: message decode, then endpoint membership and delivery. Physical xAPIC routing matches the exact destination or broadcast 0xff. Logical routing implements both xAPIC models architecturally: flat uses a one-hot eight-bit logical APIC identifier as a mask; cluster uses bits 7...4 as cluster and bits 3...0 as a one-hot member, with logical destination 0xff accepted as the all-cluster broadcast. A zero logical identifier means logical routing is not configured. Lowest-priority arbitration is lock-wide and external to the endpoint, so the endpoint verifies both membership and selection. When hardware posting is enabled, a posting failure commits no software IRR fallback; the callback's false result means no vector or notification bit was posted, making retry non-duplicating.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.4 requires local APIC delivery with APICv/AVIC posting but does not state how logical xAPIC models or fallback after an uncertain posting failure compose. Flat and cluster membership are fully determined by architecturally visible state in this layer. A software fallback after a failed hardware posting could duplicate an interrupt if the hardware update partially committed, so the definite-failure boundary is required for ownership clarity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1199, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
