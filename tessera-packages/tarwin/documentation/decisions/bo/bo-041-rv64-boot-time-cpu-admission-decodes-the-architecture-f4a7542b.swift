import DocKit

/// DocKit conversion of `BO-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-041 — rv64 boot-time CPU admission decodes the architecture port's version-1 AR-011 discovery…", path: "tarwin/decisions/bo/bo-041-rv64-boot-time-cpu-admission-decodes-the-architecture-f4a7542b")
enum DecisionBO041Rv64BootTimeCpuAdmissionDecodesF4A7542B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 boot-time CPU admission decodes the architecture port's version-1 AR-011 discovery snapshot prefix of at least seven words in tarboot itself, refining AR-010's enumeration with the implemented seventh `vlenb` word, without heap allocation or a dependency on the kernel runtime architecture package: format version, three extension-presence words, exact SBI version, mmu-type mask and hart-local `vlenb`. Mandatory admission is the complete decomposed RVA23U64/RVA23S64 closure plus H, Sstc, Svpbmt, Svinval, Svnapot, Sv48, Zicfiss, Zicfilp, Ssaia, SBI 2.0 and a nonzero power-of-two vector length. Optional feature bits are Sv57, Smmtt, Zkr, the complete rv64.zvk closure and Svvptc in bits 0...4.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RISC-V supplies extensions through device-tree or RHCT discovery rather than architectural feature registers. Tarboot must fail closed before kernel code exists, while the boot-half boundary rule is the same as BO-038 and BO-039; fixing the optional-bit encoding keeps SMP intersection and later architecture use unambiguous.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 292, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
