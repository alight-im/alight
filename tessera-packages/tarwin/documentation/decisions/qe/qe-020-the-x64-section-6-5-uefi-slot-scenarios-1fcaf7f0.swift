import DocKit

/// DocKit conversion of `QE-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-020 — The x64 section 6.5 UEFI slot scenarios are not run or simulated: their exact boundary…", path: "tarwin/decisions/qe/qe-020-the-x64-section-6-5-uefi-slot-scenarios-1fcaf7f0")
enum DecisionQE020TheX64Section65Uefi1FCAF7F0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 section 6.5 UEFI slot scenarios are not run or simulated: their exact boundary is that tarboot's boot-path test kernel has no x64 entry. Compiling the platform stand-in for x64 (QE-017) is not enough, because the scenario's evidence is a kernel reporting the slot it was entered from; a harness-written kernel would make the result evidence about the harness rather than tarboot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.5 validation needs a kernel entered through the real chain on each architecture. tarboot's test kernel implements only the aarch64 and rv64 entry states, and the x64 state differs (paging is already on); fabricating the missing kernel inside the end-to-end harness would hide exactly the subsystem boundary the run is meant to record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2746, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
