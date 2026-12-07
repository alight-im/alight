import DocKit

/// DocKit conversion of `OB-127` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-127 — Counter evidence on x64 is a bare-metal probe of the architectural performance…", path: "tarwin/decisions/ob/ob-127-counter-evidence-on-x64-is-a-bare-metal-c56ab7d5")
enum DecisionOB127CounterEvidenceOnX64IsAC56AB7D5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Counter evidence on x64 is a bare-metal probe of the architectural performance monitoring unit, not a model: `tests/X64CounterProbe` enters one QEMU q35 processor through PVH, drives `X64PmuProcessor` — the production MSR and CPUID access the kernel image uses — and checks the contract end to end: cycle and instruction counts for system and thread sessions, no counting for user mode on a processor that never leaves ring 0, thread sessions that stop with their thread, one sample a counter period, and a stopped counter that does not count. A trap anywhere is reported with its vector and return address, so a processor without architectural performance monitoring is told apart from a wrong count.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.3 requires the architectures' performance monitoring units behind one protocol. x64 is unlike both counterparts: there is no firmware delegation layer, and the supervisor itself owns the fixed and general MSRs, privilege filtering and overflow status. Only a run on a processor implementation of those MSRs proves the CPUID discovery, the event-select encodings, the freeze/release path and the wrap behavior rather than the host test's model of them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 72, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
