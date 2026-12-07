import DocKit

/// DocKit conversion of `UP-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-004 — Installation refuses a train that is not newer than the running one, refuses while a…", path: "tarwin/decisions/up/up-004-installation-refuses-a-train-that-is-not-newer-48f03be5")
enum DecisionUP004InstallationRefusesATrainThatIs48F03BE5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Installation refuses a train that is not newer than the running one, refuses while a previously armed slot has not booted, and always targets the slot the system is not running from. The slot is armed (TarwinBoot `armProtectedSlotUpdate`) only after the snapshot is published and the boot set reads back with the signed digest.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Safest reading of §29.1 with §6.5: the running slot is the fallback at every instant, and rewriting an armed slot could leave the next boot pointing at a half-written train.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2090, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
