import DocKit

/// DocKit conversion of `DV-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-035 — PowerControl's Swift surface has separate enable and rate operations for clocks, enable…", path: "tarwin/decisions/dv/dv-035-powercontrol-s-swift-surface-has-separate-enable-and-0a08d899")
enum DecisionDV035PowercontrolSSwiftSurfaceHasSeparate0A08D899 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PowerControl`'s Swift surface has separate enable and rate operations for clocks, enable and voltage operations for regulators, assert/deassert for resets, and one bus-independent device power-state operation. Resource names are exact opaque power-plane names supplied by firmware or platform drivers; pin control is not part of this surface because DeviceKit §9.2's PowerControl row names only power states, clocks, regulators and resets.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §9.2 enumerates the resource kinds PowerControl reaches but gives no operation signatures. Separate typed operations avoid encoding unrelated platform services into one overloaded command; exact opaque names preserve the power plane as authority instead of letting drivers invent register-level access. Excluding pin control follows the normative table rather than the broader §14.3 family catalog.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1143, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
