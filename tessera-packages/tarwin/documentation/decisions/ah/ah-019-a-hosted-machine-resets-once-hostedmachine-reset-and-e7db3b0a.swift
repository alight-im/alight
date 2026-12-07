import DocKit

/// DocKit conversion of `AH-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-019 — A hosted machine resets once.", path: "tarwin/decisions/ah/ah-019-a-hosted-machine-resets-once-hostedmachine-reset-and-e7db3b0a")
enum DecisionAH019AHostedMachineResetsOnceHostedmachineE7DB3B0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A hosted machine resets once. `HostedMachine.reset(_:)` (and a watchdog expiry) puts it in reset for good: every other online CPU is sent the non-maskable stop without waiting, no CPU can be brought online again, the watchdog stops, and the reset is recorded in the machine's `HostedResetDomain`. The next boot is a new `HostedMachine` created on the same domain, which holds what outlives a reset: a reserved memory region (kept by a warm reset, zeroed by a cold one) and the reset indication (kind, cause, counter, requesting CPU), read and cleared once by `takeResetIndication`. One machine at a time boots on a domain. `reset` returns on the calling host thread, which must then halt; `powerOff` gives a reset machine's halted host threads back to the test.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 item 2 requires a reserved RAM region preserved across warm reset and section 30.1 a reboot, but neither says how a hosted run models them. A host thread cannot be ended from outside, so the old boot's CPUs are halted rather than destroyed and the new boot is a new machine, which keeps the two boots' state apart.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2027, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
