import DocKit

/// DocKit conversion of `AR-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-078 — x64 terminal reset uses the FADT reset register as an exact architecture primitive…", path: "tarwin/decisions/ar/ar-078-x64-terminal-reset-uses-the-fadt-reset-register-9f2f7a31")
enum DecisionAR078X64TerminalResetUsesTheFadt9F2F7A31 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 terminal reset uses the FADT reset register as an exact architecture primitive (`tarwin-arch-x64/Sources/TarwinArchX64/ACPIReset.swift`): only ACPI's byte-wide, bit-offset-zero system-memory and system-I/O forms are admitted, a system-I/O address must name one byte inside the architectural port space, and the write is exactly the reset value through the port or the validated MMIO byte store. PCI-configuration-space reset registers are refused at this layer because their segment, bus, device and function routing belongs to the PCI enumerator's ECAM ownership; device quiescing, rollback, processor stopping and any fallback after refusal remain power-composition policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.1 requires the kernel to invoke the platform primitive only after the serialized power transition has quiesced devices, while section 5.2 makes ACPI 6.4 mandatory on UEFI x64 machines. The FADT describes several address spaces but does not give the architecture port authority to invent PCI routing, so implementing the two directly addressable spaces and failing the third closed keeps a terminal write from reaching an unintended host bridge register. Tests: `ACPIResetTests` covers register admission and validation; the port and MMIO primitives have their own exact-access tests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3073, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
