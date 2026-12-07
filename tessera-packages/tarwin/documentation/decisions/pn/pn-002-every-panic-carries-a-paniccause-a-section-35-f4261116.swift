import DocKit

/// DocKit conversion of `PN-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-002 — Every panic carries a PanicCause: a section 35 TARWIN-P code, a reason (what detected…", path: "tarwin/decisions/pn/pn-002-every-panic-carries-a-paniccause-a-section-35-f4261116")
enum DecisionPN002EveryPanicCarriesAPaniccauseAF4261116 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every panic carries a `PanicCause`: a section 35 `TARWIN-P` code, a reason (what detected the violation), the CPU, the program counter, an address and two reason-specific words. It has a 56-byte canonical encoding (magic `TPNC`, revision, reason, code, CPU, CRC-32, Monotonic time, four 64-bit words), logged under category `panic` before the record takes the log tail. Decoding refuses any damaged byte and any reason paired with a code it cannot report.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.1 lists eight invariant violations but §35 has seven codes, and the record keeps only the code; the reason and operands are what make a panic diagnosable. A checksummed fixed layout can be parsed by the recovery kernel and by tools without trusting a damaged log.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2766, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
