import DocKit

/// DocKit conversion of `PW-141` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-141 — The composition's thermal poll timer is programmed from…", path: "tarwin/decisions/pw/pw-141-the-composition-s-thermal-poll-timer-is-programmed-ce7a88a0")
enum DecisionPW141TheCompositionSThermalPollTimerCE7A88A0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The composition's thermal poll timer is programmed from `powerThermalPollDeadlineChanged`, a `PowerCallMachine` requirement mirroring the power space's `powerDeadlineChanged`. `KernelThermalSpace` retains the last announced earliest firmware-poll deadline and announces it, under the same thermal lock hold as the mutation, exactly when a firmware-zone registration, a zone removal, a poll owner's teardown or a serviced batch moves it; `UInt64.max` disarms the timer when no poll entry remains. `pollFirmwareAndApply` is the timer's fire entry and re-announces the head its batch left behind before releasing the lock, so the composition never scans `nextFirmwarePollDue` to keep its timer correct and a fire never leaves the timer programmed for a stale or already missed instant. An operation that does not move the earliest deadline — a rolled-back registration, a zone due later than the head, the exit of an owner with no entries — announces nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.4 requires firmware thermal zones to be read at their table periods, but the space only answered the next deadline on demand: a composition that failed to re-read it after every mutation would leave its timer armed to a stale instant, an immediate first read could wait a whole period or never happen, and a zone removal could leave the timer firing for work that no longer exists. Carrying the announcement inside the same serialization as the mutation makes the equality of the programmed timer and the earliest due instant structural rather than a convention every caller must remember, while change-only announcement keeps timer reprogramming proportional to real deadline movement instead of zone traffic. Tests: `PowerThermalCallTests` deadline-announcement cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 173, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
