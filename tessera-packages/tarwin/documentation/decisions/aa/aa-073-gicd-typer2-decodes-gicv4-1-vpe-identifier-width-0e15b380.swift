import DocKit

/// DocKit conversion of `AA-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-073 — GICD_TYPER2 decodes GICv4.1 vPE identifier width exactly: VIL bit 7 clear means the…", path: "tarwin/decisions/aa/aa-073-gicd-typer2-decodes-gicv4-1-vpe-identifier-width-0e15b380")
enum DecisionAA073GicdTyper2DecodesGicv41Vpe0E15B380 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        GICD_TYPER2 decodes GICv4.1 vPE identifier width exactly: VIL bit 7 clear means the architectural sixteen-bit width, while VIL set makes VID bits [4:0] the width minus one without a shift. A limited width above sixteen is malformed discovery evidence, not a larger identifier space, and is refused. `ArmGICv41DirectInjectionCapabilities` admits direct injection only when one ITS reports virtual LPIs and VMAPP, the AND-reduced redistributor evidence reports virtual LPIs and RVPEID on every CPU, and the width is valid; GITS_TYPER.VMOVP is reported separately because its absence selects the architecture's multi-ITS list movement serialization rather than removing direct injection.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.1 and 18.1 make GICv4.1 a used-when-present interrupt-controller capability, but do not say how its implementation width is discovered. Treating Linux's unmasked VID arithmetic as authoritative would let reserved width encodings describe impossible identifiers beyond the architecture's sixteen-bit command field; failing closed is the only safe reading. Requiring machine-wide redistributor evidence follows the specification's rule that a feature is present only when every core has it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2764, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
