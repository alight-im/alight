import DocKit

/// DocKit conversion of `BO-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-065 — tarboot/soc/qemu/tarwin.sh proves milestone W0's boot half with the composed Tarwin…", path: "tarwin/decisions/bo/bo-065-tarboot-soc-qemu-tarwin-sh-proves-milestone-w0-188942d2")
enum DecisionBO065TarbootSocQemuTarwinShProves188942D2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarboot/soc/qemu/tarwin.sh` proves milestone W0's boot half with the composed Tarwin image as the `kernel` member of a signed section 6.3 set: because that kernel has no console, the harness stops the machine through the QEMU monitor once tarboot reports the transfer, finds the image from the boot processor's program counter and reads the stage word of the kernel's boot record (`kernel_stage.py`) through the processor's own translation. It passes when two boots reach the established stage at different virtual bases.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §36.2 W0 asks for tarboot booting on QEMU aarch64; the kernel publishes its progress only in memory (`tessera/build/tarwin-kernel`, `BootRecord.swift`), so reading that word is the one observation that does not need a kernel change, and reading it at the virtual address also shows the kernel running on its own tables at the base tarboot drew.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1752, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
