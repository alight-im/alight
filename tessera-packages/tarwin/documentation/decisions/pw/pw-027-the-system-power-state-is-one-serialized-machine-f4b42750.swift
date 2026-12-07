import DocKit

/// DocKit conversion of `PW-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-027 — The system power state is one serialized machine with exactly the states of the §26.1 table.", path: "tarwin/decisions/pw/pw-027-the-system-power-state-is-one-serialized-machine-f4b42750")
enum DecisionPW027TheSystemPowerStateIsOneF4B42750 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The system power state is one serialized machine with exactly the states of the §26.1 table. Connected standby is a single state that continues across its maintenance wake-ups; only its phase (deep idle or maintenance) changes. A wake timer or a matching network packet starts a maintenance interval bounded by a platform-supplied Boot-time budget, after which the kernel asks to re-enter deep idle; a device interrupt or a policy change resumes to Running; a refused suspend resumes to Running; a return from deep idle with no validated cause re-enters, up to a platform-supplied limit of consecutive such returns, then resumes to Running. Off is entered only from Running and is terminal. Neither the budget nor the limit has a kernel default, and a platform that supplies no standby policy never enters connected standby.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.1 defines connected standby as suspend-to-idle *with* periodic and event wake-ups, so those wake-ups are inside the state, but it does not say which wake ends the state or how long a wake-up may last. Timers and network patterns are the two wake kinds the table names for standby; treating every other cause as leaving standby is the safe reading because a person at the device must never be left with a machine that goes back to sleep. Bounding spurious returns prevents a platform fault from cycling the machine in and out of idle on battery, and surfacing refusals lets the power service see and act on them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1811, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
