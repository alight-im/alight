import DocKit

/// DocKit conversion of `BO-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-057 — The PE32+ UEFI tarboot application is tarboot/uefi (build.sh links tarboot.efi; aarch64 only so far).", path: "tarwin/decisions/bo/bo-057-the-pe32-uefi-tarboot-application-is-tarboot-uefi-1cbed144")
enum DecisionBO057ThePe32UefiTarbootApplicationIs1CBED144 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The PE32+ UEFI `tarboot` application is `tarboot/uefi` (`build.sh` links `tarboot.efi`; aarch64 only so far). It carries the trust material it enforces as read-only data: the DER of the Tessera release root and/or the user-enrolled platform root, and the train's revocation list; `build.sh` refuses to build without a root and a list. A boot set's chain root is accepted only when byte-identical to one of them. The protected slot state and rollback counter are the TPM NV indices and Names of BO-054, reached through the TCG2 protocol; `enterMeasuredKernelOnUEFI` now reads the floor itself and raises the counter for a confirmed slot before measurement, instead of taking a floor value and a callback from its caller. Every CPU in the MADT is admitted from its own identification registers: tarboot starts each powered-off CPU with PSCI CPU_ON at a stackless probe that records the registers and calls CPU_OFF, and requires the SMC conduit and entry at EL2. After ExitBootServices it writes the data caches back by set and way and turns EL2 translation and the data cache off before sampling the section 6.6 entry state. A refusal before ExitBootServices prints its section 35 code and one fixed reason line on ConOut and returns EFI_UNSUPPORTED (EFI_SECURITY_VIOLATION for a refused boot set); after it the CPU stops.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.2 requires a PE32+ application; section 25.3 names the trust stores but not where a UEFI loader keeps them. Firmware's Secure Boot check covers every byte of the image, so roots inside it are exactly as enrolled as the image is, need no firmware variable format, and cannot be swapped on the ESP. Section 5.1 holds for every CPU, and firmware's MP services are optional and absent on much Arm firmware, while PSCI is mandatory for Tarwin. Section 6.6 demands MMU off at entry, and firmware hands over with it on. Returning to firmware on refusal lets its boot manager try the next option, which is the only recovery a refused loader can offer without a shell.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1744, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
