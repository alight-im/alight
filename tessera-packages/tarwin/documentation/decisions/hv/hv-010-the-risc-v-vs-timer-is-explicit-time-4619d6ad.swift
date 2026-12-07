import DocKit

/// DocKit conversion of `HV-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-010 — The RISC-V VS timer is explicit-time fixed value state covering htimedelta and…", path: "tarwin/decisions/hv/hv-010-the-risc-v-vs-timer-is-explicit-time-4619d6ad")
enum DecisionHV010TheRiscVVsTimerIs4619D6AD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The RISC-V VS timer is explicit-time fixed value state covering htimedelta and vstimecmp when the caller's henvcfg.STCE admission path makes the CSR visible. Virtual time is host time plus the full wrapping delta, and vstimecmp compares as a complete unsigned integer, including natural deassertion when time wraps from UInt64.max to zero. The interrupt output is the comparator level; enable and pending arbitration remain in AIA/IMSIC state. Delivery failure commits neither the CSR nor time transition. Reset compare is deterministically zero with a zero delta.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.4 names vstimecmp but does not define its representation or failure composition. Sstc defines unsigned comparison and requires the interrupt to remain posted until the compare becomes greater than time; representing that as a level avoids inventing edge state. STCE remains outside the timer because it is part of the guest environment configuration, not comparator state. Deterministic reset values are a composition choice rather than a guest architectural contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1203, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
