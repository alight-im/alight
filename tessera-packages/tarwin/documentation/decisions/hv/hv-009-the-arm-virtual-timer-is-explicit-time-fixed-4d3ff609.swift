import DocKit

/// DocKit conversion of `HV-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-009 — The Arm virtual timer is explicit-time fixed value state on the serialized vCPU/timer lane.", path: "tarwin/decisions/hv/hv-009-the-arm-virtual-timer-is-explicit-time-fixed-4d3ff609")
enum DecisionHV009TheArmVirtualTimerIsExplicit4D3FF609 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Arm virtual timer is explicit-time fixed value state on the serialized vCPU/timer lane. CNTVCT is the physical counter minus the full wrapping CNTVOFF value; CVAL and the virtual count compare as complete unsigned values. CNTV_CTL writes update only ENABLE and IMASK, while ISTATUS is computed on reads independent of those bits. CNTV_TVAL reads the low wrapping 32 bits of CVAL minus count and writes a sign-extended 32-bit delta. The PPI-27 line is level-triggered from enable, mask and the comparator; if interrupt-state delivery fails, the entire register/time transition is uncommitted and retried. Reset is deterministic CTL=0, CVAL=0 and CNTVOFF=0.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.4 requires architectural timers in kernel but does not restate the Arm timer composition or choose the ownership boundary for migration and delivery failure. Explicit time keeps cancellation and migration deterministic. Reset values are an implementation choice because architectural reset state is not a portability contract guests may depend on; atomic copied transition prevents a failed controller update from duplicating or losing a level change.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1202, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
