import DocKit

/// DocKit conversion of `BO-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-084 — tarboot/uefi/qemu/tarwin.sh repeats the proof of BO-065 for the UEFI application: the…", path: "tarwin/decisions/bo/bo-084-tarboot-uefi-qemu-tarwin-sh-repeats-the-proof-007e57de")
enum DecisionBO084TarbootUefiQemuTarwinShRepeats007E57DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarboot/uefi/qemu/tarwin.sh` repeats the proof of BO-065 for the UEFI application: the composed aarch64 kernel is the `kernel` member of a signed set booted behind the stand-in of BO-066 with Secure Boot enforcing. The application has no console once it has left boot services and so cannot report the transfer; `uefi/qemu/run.sh` therefore runs an inspecting command (`TARBOOT_INSPECT`) against the QEMU monitor once preparation is reported (BO-086), and when it first succeeds lets the machine run a settle time and inspects once more. `kernel_stage.py` resumes the machine after each read so that it can be asked again. It passes when two boots reach the established stage or a later one at different virtual bases.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The raw payload is told when to look by tarboot's last console line; under UEFI the same preparation line is BO-086, and the kernel's own stage word remains the evidence after firmware exit. The final stage is read after a settle time rather than at first sight because the kernel is still advancing when the word first appears. The script is aarch64 only for the reasons of BO-069 and BO-071.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1771, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
