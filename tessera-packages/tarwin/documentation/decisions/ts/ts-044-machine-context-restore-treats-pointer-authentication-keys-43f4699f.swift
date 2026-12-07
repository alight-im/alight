import DocKit

/// DocKit conversion of `TS-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-044 — Machine-context restore treats pointer-authentication keys, memory-tagging mode, vscale…", path: "tarwin/decisions/ts/ts-044-machine-context-restore-treats-pointer-authentication-keys-43f4699f")
enum DecisionTS044MachineContextRestoreTreatsPointerAuthentication43F4699F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Machine-context restore treats pointer-authentication keys, memory-tagging mode, vscale and system-call range as immutable process-owned access-control state, while the TCB, lazy extended-vector save mask and shadow-stack storage are thread-owned. Restoring a thread of a different process must install the incoming process state before user execution; switching threads within one process may retain it. A missing installed-state proof installs, while the same process identity with inconsistent process state or an ISA mismatch fails closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 11.2 and 11.3 assign process and thread state but not their ownership across a machine-context switch. Process identity rather than value equality decides retention because identical-looking control state still belongs to a different protection domain; failing closed prevents key, tagging or syscall-range confusion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 870, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
