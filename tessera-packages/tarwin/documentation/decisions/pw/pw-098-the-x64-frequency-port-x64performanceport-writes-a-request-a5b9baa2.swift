import DocKit

/// DocKit conversion of `PW-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-098 — The x64 frequency port (X64PerformancePort) writes a request only to a…", path: "tarwin/decisions/pw/pw-098-the-x64-frequency-port-x64performanceport-writes-a-request-a5b9baa2")
enum DecisionPW098TheX64FrequencyPortX64performanceportWritesA5B9BAA2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 frequency port (`X64PerformancePort`) writes a request only to a functional-fixed-hardware register that names IA32_PERF_CTL, IA32_HWP_REQUEST, the AMD P-state control register or the AMD collaborative request register, and only when the CPU's CPUID says it has that register. A `_PCT` control register in system I/O space, a register in a platform communication channel, and any other model specific register are not admitted: the CPU is then not driven. A value that does not fit the register's field is refused, never truncated. `x64EnablePerformanceControl` turns the matching control on per CPU, and leaves out a CPU whose firmware locked Enhanced SpeedStep off.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A write to a model specific register the CPU lacks is a general-protection fault in the kernel, so firmware's word alone is not enough (safest first). I/O-port P-state control is a system-management trap of processors older than any x64 Tarwin supports (section 2.2), and a channel transaction waits for firmware, which a call under the scheduler lock must not. A truncated value would request a different operating point than the scheduler believes it has. A CPU that is not driven keeps firmware's own frequency management, and section 26.4 rule 1 then restricts work.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1882, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
