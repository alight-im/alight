import DocKit

/// DocKit conversion of `AR-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-004 — The rv64 AIA implementation treats IMSIC EIP/EIE files as arrays of 32-bit…", path: "tarwin/decisions/ar/ar-004-the-rv64-aia-implementation-treats-imsic-eip-eie-98e7ea9e")
enum DecisionAR004TheRv64AiaImplementationTreatsImsic98E7EA9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 AIA implementation treats IMSIC EIP/EIE files as arrays of 32-bit indirect-register lanes, so identity `n` selects lane `n / 32` and bit `n % 32`; identity zero is invalid. APLIC wired MSI routes use supervisor MSI delivery with the domain's big-endian bit clear and IMSIC target identities no greater than the interrupt file's implemented identity count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin requires IMSIC and APLIC but not their programming model. The AIA indirect registers are 32-bit lanes rather than bit positions in one flat CSR value; making lane and bit selection explicit prevents the high identities required on real machines from being folded into lane zero, while MSI delivery is the only APLIC mode that can target a supervisor IMSIC interrupt file.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1318, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
