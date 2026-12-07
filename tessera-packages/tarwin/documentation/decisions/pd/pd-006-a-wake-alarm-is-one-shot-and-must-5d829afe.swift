import DocKit

/// DocKit conversion of `PD-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-006 — A wake alarm is one-shot and must be strictly in the device's future: a target at or…", path: "tarwin/decisions/pd/pd-006-a-wake-alarm-is-one-shot-and-must-5d829afe")
enum DecisionPD006AWakeAlarmIsOneShot5D829AFE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A wake alarm is one-shot and must be strictly in the device's future: a target at or before the device's current time, or one the device passes while it is being armed, is refused with `invalidRequest` and left disarmed rather than fired immediately. The CMOS clock refuses alarms 24 hours or more ahead with `unsupported`. Constructing a driver disarms any alarm a previous driver instance left.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The family does not define alarm edge cases. A late alarm that silently never fires leaves a machine asleep, and one fired "immediately" hides the caller's race; refusing makes the time service choose. The MC146818 compares time of day only, so a later alarm would fire a day early. Tarwin §19.6 restarts drivers; an inherited alarm would wake for a client that no longer exists.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2156, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
