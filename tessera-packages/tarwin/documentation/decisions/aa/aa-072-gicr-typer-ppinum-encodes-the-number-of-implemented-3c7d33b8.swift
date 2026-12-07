import DocKit

/// DocKit conversion of `AA-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-072 — GICR_TYPER.PPInum encodes the number of implemented 32-bit private-interrupt register…", path: "tarwin/decisions/aa/aa-072-gicr-typer-ppinum-encodes-the-number-of-implemented-3c7d33b8")
enum DecisionAA072GicrTyperPpinumEncodesTheNumber3C7D33B8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        GICR_TYPER.PPInum encodes the number of implemented 32-bit private-interrupt register frames as one, two or three for values zero, one and two. The architecture package therefore reports 16, 48 or 80 implemented PPIs respectively (the counts exclude the sixteen SGIs but include the ordinary PPIs), maps extended PPI INTID 1056 to bit 32 of the contiguous redistributor register files, and admits an extended PPI for group, priority and enable programming only when that CPU's own TYPER evidence includes it. A reserved PPInum encoding refuses private-interrupt programming rather than assuming any extended register frame.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.1 makes the GICv3 interrupt controller mandatory but leaves implementation-described extended-PPI capacity to architectural discovery. Treating the architectural INTID range 1056...1119 as always present writes unimplemented redistributor registers on a GIC with fewer extended PPIs, while treating encoding two as only 64 total PPIs truncates the final sixteen implemented extended PPIs. Per-redistributor evidence is required on a heterogeneous implementation, and failing closed is the only safe meaning of a reserved capability encoding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2763, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
