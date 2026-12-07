import DocKit

/// DocKit conversion of `AR-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-040 — rv64 Zkr entropy access is one exact csrrw rd, seed, x0 poll followed by fail-closed decoding.", path: "tarwin/decisions/ar/ar-040-rv64-zkr-entropy-access-is-one-exact-csrrw-162afb52")
enum DecisionAR040Rv64ZkrEntropyAccessIsOne162AFB52 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 Zkr entropy access is one exact `csrrw rd, seed, x0` poll followed by fail-closed decoding. Reserved/custom bits 29...16 have no baseline Tarwin meaning and are ignored; entropy bits are meaningful only in ES16, so nonzero low bits in BIST/WAIT/DEAD or nonzero upper XLEN bits are malformed machine evidence. BIST, WAIT, ES16 and DEAD remain distinct outcomes, with no hidden retry or conversion of WAIT into failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The Zkr specification requires a read-write access and explicitly makes read-only CSRR forms illegal, while Tarwin does not define retry or health policy. Preserving every architectural status keeps security evidence available to the random composition; ignoring reserved/custom fields follows the external contract rather than inventing incompatibility with legitimate implementations, and validating entropy presence by state prevents a faulting DEAD source from being consumed as randomness.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1722, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
