import DocKit

/// DocKit conversion of `BO-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-049 — A UEFI boot-set archive and its detached signature are admitted only as one same-volume pair.", path: "tarwin/decisions/bo/bo-049-a-uefi-boot-set-archive-and-its-detached-9e1b808e")
enum DecisionBO049AUefiBootSetArchiveAnd9E1B808E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A UEFI boot-set archive and its detached signature are admitted only as one same-volume pair. A and B pair `\EFI\TARWIN\BOOT-?.TIR` with the corresponding `.SIG` on the volume that launched tarboot. Recovery enumeration scans every simple-file-system handle except the launching volume and accepts exactly one volume containing both `BOOT-RECOVERY.TIR` and `BOOT-RECOVERY.SIG`; a partial pair, multiple complete pairs, any unreadable inventory or a complete pair split across volumes is a boot refusal. Both files are size-measured, page-reserved and read through their open file instances before authentication, and the UEFI composition passes exactly those pinned bytes to the archive-signature boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-048 fixes the detached signature names and transcript, while §6.5 requires one recovery partition, but neither says how volume enumeration proves that a detached signature belongs to the object being booted. Independently accepting one archive volume and one signature volume would permit cross-volume substitution even though each file was individually unique. Treating partial copies as uncertainty is deliberately stricter than ordinary file lookup: recovery is installation authority, so ambiguous or damaged inventory must fail closed rather than pair unrelated artifacts.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1737, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
