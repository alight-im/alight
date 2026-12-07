import DocKit

/// DocKit conversion of `BO-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-093 — The boot-path test kernel's x64 entry captures CR0, CR4, EFER.LME/LMA and RFLAGS before…", path: "tarwin/decisions/bo/bo-093-the-boot-path-test-kernel-s-x64-entry-36f2654b")
enum DecisionBO093TheBootPathTestKernelS36F2654B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The boot-path test kernel's x64 entry captures CR0, CR4, EFER.LME/LMA and RFLAGS before touching them, then switches to its own stack; it requires long mode, protected-mode paging, tarboot's four-level translation and interrupts off. Its ACPI serial console is the SPCR device in memory or x86 port space, QEMU's firmware-configuration file is read through ports 0x510/0x511 on x64, power-off is q35's ACPI S5 write and warm reset is the PC reset-control port. The kernel does not pretend to count halted application processors itself: tarboot refuses transfer unless its INIT hold proof passed, and X64TransferProbe has QEMU verify that state externally.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 names the x64 state but not how a test kernel is to observe serial output, firmware files or machine power after boot services. These are machine mechanisms of the QEMU chain rather than production policy. Re-reading AP state from the test kernel would require taking over the interrupt controller whose state is itself the evidence, so the check is left where it is meaningful: tarboot's pre-entry validator and the external transfer probe.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 363, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
