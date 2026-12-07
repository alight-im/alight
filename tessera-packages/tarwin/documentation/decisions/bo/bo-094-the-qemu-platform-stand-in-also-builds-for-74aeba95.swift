import DocKit

/// DocKit conversion of `BO-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-094 — The QEMU platform stand-in also builds for rv64.", path: "tarwin/decisions/bo/bo-094-the-qemu-platform-stand-in-also-builds-for-74aeba95")
enum DecisionBO094TheQemuPlatformStandInAlso74AEBA95 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The QEMU platform stand-in also builds for rv64. Its image is a flat copy of a position-independent ELF behind the same PE32+ RISC-V header form as tarboot's rv64 application: the entry applies the ELF relative relocations itself and the PE base-relocation block is empty. QEMU's stock RISC-V EDK II is not a Secure Boot build, so the rv64 validation scenarios take the firmware and variable-store template from SECURE_FIRMWARE_RV64 and SECURE_FIRMWARE_RV64_VARS.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 includes rv64 machines and section 6.2 puts them on the UEFI chain, so the stand-in cannot remain aarch64/x64-only once the boot-path test kernel already has an rv64 entry. No PE-producing RISC-V linker exists in the toolchains the build may use; reusing tarboot's proven flat-image form keeps firmware loading, signing and Secure Boot enforcement exactly the same exercise as for tarboot itself.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 364, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
