import DocKit

/// DocKit conversion of `AX-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-013 — x64 common exception/interrupt entry executes cld before interpreting or dispatching kernel state.", path: "tarwin/decisions/ax/ax-013-x64-common-exception-interrupt-entry-executes-cld-before-2e2e5629")
enum DecisionAX013X64CommonExceptionInterruptEntryExecutes2E2E5629 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 common exception/interrupt entry executes `cld` before interpreting or dispatching kernel state. SYSCALL already clears DF through SFMASK, but faults and interrupts can arrive with user DF set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The x64 kernel ABI, like the System V ABI, requires DF clear for kernel code. Clearing it at the architectural entry removes the user-controlled register class at its root instead of relying on every kernel path to tolerate a reversed direction flag.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1335, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
