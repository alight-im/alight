import DocKit

/// DocKit conversion of `BO-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-025 — tarboot carries its own no-allocation boot-half image inspection and…", path: "tarwin/decisions/bo/bo-025-tarboot-carries-its-own-no-allocation-boot-half-94995be8")
enum DecisionBO025TarbootCarriesItsOwnNoAllocation94995BE8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tarboot carries its own no-allocation boot-half image inspection and kernel-installation surface (ELF64 structure and Tessera notes, PT_LOAD ordering, RELR relocation application, train/feature/svec admission) in `tarboot/Sources/Tarboot/BootLoader/`, adapted from the same TVISA/Tessera-profile semantics the kernel loader implements. The boot loader never links the hosted `tarwin-loader` package.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.2 and §8 require tarboot in the no-allocation kernel profile while §7.5 and LD-006 make tarboot the only entity that inspects and relocates the kernel image before the kernel loader exists. The hosted loader package's certificate-chain, RIDL and heap-using user-process machinery can neither compile in the boot profile nor run before boot services exit; the boot half of section 7 is exactly image structure, notes, segment order and relative relocations. Keeping the surfaces separate lets either side be unified later as a linking exercise without weakening validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 298, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
