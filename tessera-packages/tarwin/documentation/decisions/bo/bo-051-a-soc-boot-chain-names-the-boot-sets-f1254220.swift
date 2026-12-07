import DocKit

/// DocKit conversion of `BO-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-051 — A SoC boot chain names the boot sets it loaded for the raw tarboot payload in the…", path: "tarwin/decisions/bo/bo-051-a-soc-boot-chain-names-the-boot-sets-f1254220")
enum DecisionBO051ASocBootChainNamesTheF1254220 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A SoC boot chain names the boot sets it loaded for the raw `tarboot` payload in the `/chosen` node of the device tree it passes: `tarwin,boot-set-a`, `tarwin,boot-set-b` and `tarwin,boot-set-recovery`, each exactly four big-endian 64-bit words (archive physical base, archive byte count, detached-signature physical base, signature byte count). The archive base is 4 KiB aligned. The inventory is read only after the whole tree validates; a second `/chosen`, a repeated property, another value size, an empty or wrapping extent, or any overlap between the named extents refuses the whole inventory. A slot the chain did not load is absent, and protected selection of an absent slot finds no boot object; the payload never substitutes another slot. Platform devices the payload needs (the TPM register window, the console) are located only as the single enabled root-level node carrying the expected `compatible` string, with two address and two size cells.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.2 gives the UEFI path a file system to read the boot set from but says only that a SoC chain enters the raw payload with a device tree; how the payload finds the archive and its BO-048 detached signature is unspecified. `/chosen` is the DTSpec node for boot-chain parameters, the fixed four-word value needs no cell-geometry interpretation, and the three names mirror the UEFI object names of BO-023 and BO-035. Refusing an ambiguous inventory keeps the choice of boot set with protected selection alone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1739, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
