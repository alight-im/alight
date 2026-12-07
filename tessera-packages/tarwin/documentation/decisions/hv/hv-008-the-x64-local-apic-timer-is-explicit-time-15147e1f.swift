import DocKit

/// DocKit conversion of `HV-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-008 — The x64 local-APIC timer is explicit-time fixed value state advanced on the serialized…", path: "tarwin/decisions/hv/hv-008-the-x64-local-apic-timer-is-explicit-time-15147e1f")
enum DecisionHV008TheX64LocalApicTimerIs15147E1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 local-APIC timer is explicit-time fixed value state advanced on the serialized vCPU/timer lane; it hides neither a host clock nor frequency conversion. Divide-configuration bits 0, 1 and 3 use the architectural encoding 0,1,2,3,8,9,10,11 → 2,4,8,16,32,64,128,1. Writing the initial count reloads the current count; division keeps a sub-tick remainder so repeated small intervals do not drift, while changing the divisor resets only that remainder. The countdown is retained but stopped in TSC-deadline mode. A nonzero deadline arms one edge and zero disarms it. An expiration while masked or carrying an undeliverable low vector still advances time but generates no signal; a failed valid signal commits no part of the timer transition and the caller retries the same elapsed interval.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.4 requires the architectural timers in kernel but not the representation needed to compose exact emulation with definite host delivery. Explicit elapsed-time input makes migration, cancellation and tests deterministic instead of hiding a second clock source. Exact divider arithmetic avoids cumulative rounding error in long-running guests. Treating expiration as edge-like matches the local-APIC interrupt model, while atomic copied transition is required because a signal failure cannot prove whether interrupt state was partially committed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1201, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
