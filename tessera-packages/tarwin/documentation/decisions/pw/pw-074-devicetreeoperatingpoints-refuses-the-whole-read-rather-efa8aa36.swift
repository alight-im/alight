import DocKit

/// DocKit conversion of `PW-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-074 — deviceTreeOperatingPoints refuses the whole read rather than reading in part…", path: "tarwin/decisions/pw/pw-074-devicetreeoperatingpoints-refuses-the-whole-read-rather-efa8aa36")
enum DecisionPW074DevicetreeoperatingpointsRefusesTheWholeReadRatherEFA8AA36 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `deviceTreeOperatingPoints` refuses the whole read rather than reading in part: `malformedTable` for a property stated twice, a rate that is not whole 64-bit values or is zero, an enabled point with no rate, a zero or ragged voltage or power, stated power whose sum overflows, one frequency twice in a table, more than one `opp-suspend` point, or two tables with one handle; `unknownTable` for a CPU the kernel runs whose `operating-points-v2` is not exactly one handle of a table in the tree; `malformedTree` for a zero or repeated coefficient or capacity. A table without a handle, which nothing can name, is no table, and a disabled point is no point.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The same rule as the idle-state and thermal decoders (PW-060, PW-062): a table read in part would have the ledger charge some frequencies and silently not others for a reason no one can see afterwards. Several tables per CPU select one by a hardware property the kernel has no reader for, so choosing the first would be a guess.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1858, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
