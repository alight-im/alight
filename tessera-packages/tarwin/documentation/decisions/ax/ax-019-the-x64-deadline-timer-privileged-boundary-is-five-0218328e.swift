import DocKit

/// DocKit conversion of `AX-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-019 — The x64 deadline-timer privileged boundary is five exact architectural operations…", path: "tarwin/decisions/ax/ax-019-the-x64-deadline-timer-privileged-boundary-is-five-0218328e")
enum DecisionAX019TheX64DeadlineTimerPrivilegedBoundary0218328E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 deadline-timer privileged boundary is five exact architectural operations: interrupt masking evidence is RFLAGS.IF inverted, IA32_APIC_BASE is MSR `0x1b`, the x2APIC spurious-vector and LVT-timer registers are MSRs `0x80f` and `0x832`, and programming the deadline writes only IA32_TSC_DEADLINE `0x6e0`. The primitive never switches APIC mode, installs a vector, unmasks the LVT or substitutes a periodic timer. Cross-assembled conformance compares every Swift `@_extern` import with the assembly object's exports on both x64 and rv64.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5 requires x2APIC and invariant-TSC deadline mode, but the specification does not choose the register boundary between Swift composition and privileged assembly. Keeping mode/vector policy in Swift and single MSR operations in assembly makes each precondition auditable; requiring the complete extern export set removes the host-build blind spot in which a missing privileged body links nowhere because the declarations are compiled out.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1347, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
