import DocKit

/// DocKit conversion of `SE-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-050 — The security half of the section 25.8 table has a row for every CPU model the…", path: "tarwin/decisions/se/se-050-the-security-half-of-the-section-25-8-305ad2eb")
enum DecisionSE050TheSecurityHalfOfTheSection305AD2EB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The security half of the section 25.8 table has a row for every CPU model the architecture halves (`ArmSpeculationModelTable`, `X64SpeculationModelTable`) can mitigate, and `conformance/tests/SecurityConformanceTests/SpeculationModels.swift` fails when one gains a model the other lacks. Every row requires the full boundary set; a row differs only in whether core scheduling is required, which is set for models with more than one hardware thread per core and for rows that cover models of unknown threading. Two rows cover software models: aarch64 implementer 0x00 part 0x051 (the QEMU `max` CPU) and rv64 vendor zero with any architecture and implementation identifier. An rv64 row may leave the architecture or implementation identifier unpinned; a vendor is always pinned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 keeps one table but two packages hold it, and they had drifted: the security seed knew one Arm part and no Zen 5, so a machine the entry path could protect was refused. A class the hardware already satisfies costs nothing, so no row needs a smaller set, and core scheduling constrains nothing on a single-threaded core. The emulator suites of section 34.1 boot those two software CPUs; without rows the composed kernel would have to bypass the table to run them. Vendor zero is the privileged architecture's identity for non-commercial implementations and QEMU puts its own version in the other two fields, so an exact match cannot name it. Commercial rv64 vendors stay without rows until they publish guidance.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2387, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
