import DocKit

/// DocKit conversion of `BO-140` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-140 — x64 startup has transport-specific composition drives that consume admitted artifacts…", path: "tarwin/decisions/bo/bo-140-x64-startup-has-transport-specific-composition-drives-that-64e725e0")
enum DecisionBO140X64StartupHasTransportSpecificComposition64E725E0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 startup has transport-specific composition drives that consume admitted artifacts rather than merely requiring their existence. `driveX64InitSipiSipiStartup` has no trampoline parameter and always passes the one admitted ownership-proven page to the architectural INIT-SIPI-SIPI transaction; `driveX64WakeupMailboxStartup` likewise has no mailbox-binding or trampoline parameter and passes the one admitted binding and page to the mailbox transaction. A controller admitted for the other x64 transport is exact pre-machine `x64StartupTransportMismatch` evidence. Ordering, inventory identity, mechanism and overlap refusals consume nothing; consumption occurs before the first machine-visible doorbell and is never reset after an architecture transaction failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-139 proved artifact ownership but the raw drive still trusted an issue closure to use that artifact. The production composition path closes the substitution hole inside the composition: only caller-owned mailbox mapping, physical-mapping evidence and the ACPI entry offset remain caller evidence. The raw drive remains for non-x64 architectures and transport experiments, not for x64 production startup.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 80, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
