import DocKit

/// DocKit conversion of `IM-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-013 — Code that runs at the physical placement may not use a relocated pointer: tarboot…", path: "tarwin/decisions/im/im-013-code-that-runs-at-the-physical-placement-may-e63e3f87")
enum DecisionIM013CodeThatRunsAtThePhysicalE63E3F87 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Code that runs at the physical placement may not use a relocated pointer: tarboot relocated them for the virtual base. Linker addresses come as numbers from a relocated slot table and are converted with the placement difference; the global offset table is kept inside the relocated read-only data, rebased to the physical placement as the first act of the bootstrap and restored through the direct map before the transition window is dropped. The build refuses an image whose first bootstrap functions reference the offset table or the stack guard.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.5 allows only relative relocations applied by tarboot, and §6.6 enters before those addresses are mapped. The compiler reaches the stack protector's guard through the offset table on aarch64 and rv64, so the table cannot be linked away.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2256, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
