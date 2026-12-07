import DocKit

/// DocKit conversion of `HS-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-003 — LibTessera apps run as their signed Tarwin ELF images.", path: "tarwin/decisions/hs/hs-003-libtessera-apps-run-as-their-signed-tarwin-elf-0c2df832")
enum DecisionHS003LibtesseraAppsRunAsTheirSigned0C2DF832 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTessera apps run as their signed Tarwin ELF images. The task host maps them; nothing is relinked as Mach-O.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 551, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
