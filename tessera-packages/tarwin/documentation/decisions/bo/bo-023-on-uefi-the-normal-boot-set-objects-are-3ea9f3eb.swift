import DocKit

/// DocKit conversion of `BO-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-023 — On UEFI the normal boot-set objects are absolute same-volume paths…", path: "tarwin/decisions/bo/bo-023-on-uefi-the-normal-boot-set-objects-are-3ea9f3eb")
enum DecisionBO023OnUefiTheNormalBootSet3EA9F3EB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On UEFI the normal boot-set objects are absolute same-volume paths `\EFI\TARWIN\BOOT-A.TIR` and `\EFI\TARWIN\BOOT-B.TIR`. Protected selection chooses exactly one object before it is read; persistence uncertainty has no path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§6.2 and 6.5 require separate A/B boot sets but do not name their ESP objects. Fixed exact paths let the installer, tarboot and update service agree without a search order or mutable boot-menu input, while keeping the authenticated slot byte in the boot configuration as the security check that the selected object belongs to the chosen path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 285, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
