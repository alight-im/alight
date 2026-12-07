import DocKit

/// DocKit conversion of `PW-144` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-144 — WakeSourceRegistry keeps the registrations armed for the current sleep on an intrusive…", path: "tarwin/decisions/pw/pw-144-wakesourceregistry-keeps-the-registrations-armed-for-the-2b014fb3")
enum DecisionPW144WakesourceregistryKeepsTheRegistrationsArmedFor2B014FB3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `WakeSourceRegistry` keeps the registrations armed for the current sleep on an intrusive doubly linked list as well as marking their slots. `armForSleep` links a registration only after its platform operation succeeds; rollback unlinks it after the reverse-order rollback operation, and `disarmForSleep` walks the armed list, unlinking only successful disarms while refused operations remain linked for the serialized recovery retry. Arming and audit still follow the live-registration list because their output is every live registration, but resume disarm and recovery are proportional to platform work still owed rather than to live registrations that were disabled or deselected and never armed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 makes resume and recovery exact about what was armed, but scanning every live registration to find those marks made each retry cost more as unrelated drivers registered disabled or deselected sources. The armed list is the same fixed ownership as the registry's other intrusive indexes: it adds no allocation, preserves arming order for the platform callbacks, and keeps a refused disarm visible to the next recovery pass without rescanning sources that have no platform operation to undo. Benchmark: `ScaleBenchmarks.testWakeSourceResumeDisarmCostDoesNotGrowWithUnarmedRegistrations`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 154, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
