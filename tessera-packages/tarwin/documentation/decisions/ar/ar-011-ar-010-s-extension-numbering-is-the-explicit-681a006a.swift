import DocKit

/// DocKit conversion of `AR-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-011 — AR-010's extension numbering is the explicit RvExtensionBit table rather than an…", path: "tarwin/decisions/ar/ar-011-ar-010-s-extension-numbering-is-the-explicit-681a006a")
enum DecisionAR011Ar010SExtensionNumberingIs681A006A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AR-010's extension numbering is the explicit `RvExtensionBit` table rather than an inferred alphabetical position. The mandatory closure is the complete decomposed RVA23U64 and RVA23S64 profile: vector `V`, `Zvfhmin`, `Zvbb`, `Zvkt`, `Za64rs`, `Supm`, `Zifencei`, `Ss1p13`, the Sv39/Svbare/page-table behavioral facts, counter and pointer-masking facts, `Sscofpmf`, `Ssu64xl`, and every augmented-hypervisor fact in Sha are required in addition to Tarwin's explicit H, Sstc, Svpbmt, Svinval, Svnapot, Sv48, Zicfiss, Zicfilp, Ssaia and SBI 2 facts. The rv64.zvk optional fact means every feature TVISA's rv64.zvk target adds, not a miscellaneous `zvk` bit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §5.1 names the RVA23S64 supervisor profile, not a small subset of it. The first closure omitted the vector, pointer-masking, reservation and supervisor behavioral requirements and would have admitted non-profile hardware. An explicit table is the root fix because extension ordering conventions differ across RISC-V documents and must not silently renumber a boot-chain snapshot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1329, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
