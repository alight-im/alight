import DocKit

/// DocKit conversion of `BO-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-063 — Every module of both tarboot programs, and the QEMU test kernel, is compiled for strict…", path: "tarwin/decisions/bo/bo-063-every-module-of-both-tarboot-programs-and-the-09e68310")
enum DecisionBO063EveryModuleOfBothTarbootPrograms09E68310 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every module of both tarboot programs, and the QEMU test kernel, is compiled for strict alignment (`-mstrict-align`): no load or store may rely on an unaligned access.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The raw payload always runs with the MMU off, and the UEFI application does after it leaves firmware's translation; there every data access is to Device memory, where an unaligned access takes an alignment fault (Arm ARM D8 with SCTLR.M clear). The optimizer otherwise merges byte accesses into unaligned word accesses: under QEMU 10.1 the payload took a data abort (ESR 0x96000061) before its first console line, which QEMU 8.2 did not model. The fault is a property of the architecture, so the flag belongs to the build, not to one code site.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1750, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
