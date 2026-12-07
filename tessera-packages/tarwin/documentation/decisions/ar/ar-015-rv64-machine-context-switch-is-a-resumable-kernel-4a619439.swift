import DocKit

/// DocKit conversion of `AR-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-015 — rv64 machine-context switch is a resumable kernel operation: returning into a…", path: "tarwin/decisions/ar/ar-015-rv64-machine-context-switch-is-a-resumable-kernel-4a619439")
enum DecisionAR015Rv64MachineContextSwitchIsA4A619439 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 machine-context switch is a resumable kernel operation: returning into a previously saved continuation is the normal reschedule path, not a corruption. Thread-entry noreturn discipline applies only to the initial thread function path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The primitive saves the caller's return address and stack in the outgoing context precisely so a later switch can resume it. Treating that return as fatal made every second dispatch of a thread impossible; removing the false postcondition restores the standard context-switch contract without weakening validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1337, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
