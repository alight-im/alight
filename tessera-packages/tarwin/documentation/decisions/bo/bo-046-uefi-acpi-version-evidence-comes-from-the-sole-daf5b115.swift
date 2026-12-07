import DocKit

/// DocKit conversion of `BO-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-046 — UEFI ACPI-version evidence comes from the sole checksum-valid FADT reached through the…", path: "tarwin/decisions/bo/bo-046-uefi-acpi-version-evidence-comes-from-the-sole-daf5b115")
enum DecisionBO046UefiAcpiVersionEvidenceComesFromDAF5B115 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        UEFI ACPI-version evidence comes from the sole checksum-valid FADT reached through the validated RSDP/XSDT chain: byte 8 is the major version, and for the ACPI 5.1-or-later extended layout only the low nibble of byte 131 is the minor version; the high nibble is errata evidence and never numeric minor magnitude. A missing, duplicate, malformed or unreachable FADT is no version evidence, and the normalized section 5.2 admission requires at least 6.4.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5.2 mandates ACPI 6.4 on UEFI systems but does not say where a boot loader reads the version. The ACPI specification defines the FADT major/minor fields as following the specification version in lock-step and separates errata into the high nibble, so using those exact bytes avoids both unsupported-firmware admission and errata letters being mistaken for later minor versions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1561, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
