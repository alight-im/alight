import DocKit

/// DocKit conversion of `AX-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-007 — x64 first user entry installs the thread-control-block address in IA32_FS_BASE and the…", path: "tarwin/decisions/ax/ax-007-x64-first-user-entry-installs-the-thread-control-d4b6df77")
enum DecisionAX007X64FirstUserEntryInstallsTheD4B6DF77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 first user entry installs the thread-control-block address in `IA32_FS_BASE` and the user shadow-stack pointer in `IA32_PL3_SSP` immediately before IRET. A newly allocated user shadow stack starts empty at its page-aligned end; no restore token is written for a first entry. User shadow-stack PTEs use the architectural Write=0, Dirty=1, User=1, NX encoding and are inserted only through a dedicated translation operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 requires the TCB pointer and user shadow stacks but does not name x64's register mechanism. FS base is the x64 thread-pointer base, `IA32_PL3_SSP` is the architectural suspended-user SSP, and Linux's CET implementation uses the same empty initial top-of-shadow-stack representation. Separating shadow-stack insertion prevents ordinary read-only data construction from accidentally producing the control-flow-sensitive Write=0/Dirty=1 encoding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1321, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
