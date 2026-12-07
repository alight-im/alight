import DocKit

/// DocKit conversion of `PW-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-047 — A wake source carries two independent bits: enabled, set by its owning driver, and…", path: "tarwin/decisions/pw/pw-047-a-wake-source-carries-two-independent-bits-enabled-8a11ed8a")
enum DecisionPW047AWakeSourceCarriesTwoIndependent8A11ED8A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A wake source carries two independent bits: `enabled`, set by its owning driver, and `selected`, set by the power service through the Power resource. A sleep arms the source only when both are set, a new source is selected, and neither bit can be changed while the source is armed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md section 16.4 says devices declare wake capability and the power service selects enabled wake events; §26.2 only lists the sources. With one shared bit the owner could re-enable what the power service turned off (or the reverse).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1831, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
