import DocKit

/// DocKit conversion of `PW-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-021 — System-sleep admission requires the folded systemSleepAdmission result alongside the…", path: "tarwin/decisions/pw/pw-021-system-sleep-admission-requires-the-folded-304b1a2c")
enum DecisionPW021SystemSleepAdmissionRequiresTheFolded304B1A2C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        System-sleep admission requires the folded `systemSleepAdmission` result alongside the folded `TimerWakePlan`. `.refuseMonotonicWakeSource` maps to `.blocked`, not `.unsupported`: cancelling, draining or unmarking that timer can make a later suspend cycle admissible, while the sleep mode itself remains supported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §17.2 says wake-marked timers wake the system, but §17.1 defines Monotonic as not advancing during sleep. tarwin-time owns the exact resolution of that tension and exposes it separately from the programmable Boot wake plan; passing both pieces of evidence prevents power admission from treating a monotonic wake-source timer's `.none` plan as absence of a wake-source constraint.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1115, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
