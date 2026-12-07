import DocKit

/// DocKit conversion of `AH-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-070 — Sections 12.7 and 26.1 have a CPU enter the idle state the governor chose, and section…", path: "tarwin/decisions/ah/ah-070-sections-12-7-and-26-1-have-a-5a44d1a9")
enum DecisionAH070Sections127And2615A44D1A9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Sections 12.7 and 26.1 have a CPU enter the idle state the governor chose, and section 5.2 has the states described by firmware tables, which name each state by the call that enters it (the PSCI `CPU_SUSPEND` power state, an MWAIT hint, a port); no section says how a hosted machine's states are entered, and `enterIdleState` took a place in the CPU's table, so the path a kernel runs on hardware (a firmware call that can reject or deny) had nothing to run against. The hosted machine's firmware is a PSCI platform's (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/IdleEntry.swift`): every state but the architectural wait at the head of a table has a power state, a 16-bit identifier with bit 16 set when context is lost, given when a table is installed and kept for the machine's life, so one state is one power state on every CPU and in both the tree and `_LPI`. Firmware knows a state to the microsecond, as its tables state it: states that differ only below that are one power state. `enterIdle(by:)` enters the wait whatever the table holds (counted in the residency counts only when it is the table's first state), rejects a parameter that is not a state of the calling CPU, MONITOR/MWAIT and port reads, and maps the machine's refusals (interrupts unmasked, registers live, alias open, no CPU) to "refused". A test can make the firmware not take a described state or deny a number of calls; installing a table ends both.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A kernel must be able to run its real idle entry path (`IdleEntryPort`, withdrawal of rejected states, the architectural wait as fallback) in host tests; a stable power state is what a platform has, and deciding it at installation keeps a call from depending on the size of the machine (`testFirmwareIdleCallDoesNotGrowWithMachineSizeOrPowerStates`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2078, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
