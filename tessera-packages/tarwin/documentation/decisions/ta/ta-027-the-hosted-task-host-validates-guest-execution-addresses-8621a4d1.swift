import DocKit

/// DocKit conversion of `TA-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-027 — The hosted task host validates guest execution addresses before touching a Mach thread…", path: "tarwin/decisions/ta/ta-027-the-hosted-task-host-validates-guest-execution-addresses-8621a4d1")
enum DecisionTA027TheHostedTaskHostValidatesGuest8621A4D1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted task host validates guest execution addresses before touching a Mach thread: a created thread’s entry PC, initial stack pointer and TLS/TCB address must name bytes in the task window below the gate page, and `setThreadState` applies the same confinement to the replacement PC and stack pointer. Out-of-window and gate-page state is refused as invalid before register mutation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hosted kernel remains authoritative for the map and thread state, but the task host is the final Mach-thread mutation edge and previously trusted these pointers completely. A malformed or racing command could install a PC, stack or TCB outside the reserved guest window, or inside the gate page that belongs to the syscall/TLS mechanism rather than user execution state. Fail-closed validation does not prove the addresses are mapped or correctly protected — that remains the kernel’s authoritative-policy responsibility — but it prevents the host-specific executor from ever pointing a real Mach thread outside the hosted task’s address envelope. Tests: `spawnedSandboxedTaskRunsLifecycleCommands` covers invalid creation and replacement-state addresses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 28, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
