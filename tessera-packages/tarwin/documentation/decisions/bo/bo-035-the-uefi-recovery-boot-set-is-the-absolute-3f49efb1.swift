import DocKit

/// DocKit conversion of `BO-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-035 — The UEFI recovery boot set is the absolute path \\EFI\\TARWIN\\BOOT-RECOVERY.TIR on…", path: "tarwin/decisions/bo/bo-035-the-uefi-recovery-boot-set-is-the-absolute-3f49efb1")
enum DecisionBO035TheUefiRecoveryBootSetIs3F49EFB1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The UEFI recovery boot set is the absolute path `\EFI\TARWIN\BOOT-RECOVERY.TIR` on exactly one Simple File System volume other than the volume that launched tarboot. tarboot exhaustively enumerates the complete firmware handle list in caller-owned scratch, skips the launch volume, treats zero, multiple or partially enumerable readable recovery objects as no boot, and then measures, reserves and reads the object through the selected volume. This is not a search-order fallback: every handle is inspected before the singleton result is accepted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.5 requires the recovery boot set to live in its own partition but does not name a partition or file format. UEFI exposes file-system volumes rather than portable partition labels through the boot-service file protocols, so the enforceable loader contract is separation from the launch volume plus installation uniqueness. Authenticity still comes only from the same signed archive chain; the scan chooses where bytes are read, never whether they are trusted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 286, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
