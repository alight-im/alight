import DocKit

/// DocKit conversion of `PW-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-065 — A processor's _LPI (revision 0) is flattened with the _LPI of each processor container…", path: "tarwin/decisions/pw/pw-065-a-processor-s-lpi-revision-0-is-flattened-99e97137")
enum DecisionPW065AProcessorSLpiRevision099E97137 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A processor's `_LPI` (revision 0) is flattened with the `_LPI` of each processor container (`ACPI0010`) above it, innermost first, as platform-coordinated entry (ACPI 6.5 §8.4.3.3): the processor's own enabled states come first, then for each container state every state below whose Enabled Parent State is at least that state's 1-based index. A container entry method that is a nonzero integer is added to the entry register's address and one that is a register replaces it; an integer of zero, or a state whose Flags bit 0 is clear, gives nothing. The combined state's wake latency is the sum, its minimum residency the larger, and it loses context when either state does. A processor's own state must be entered by a register. `_LPI` is preferred to `_CST` when a processor has both. OS-initiated coordination is not used.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification defines the composition and Arm's and RISC-V's FFH bindings rely on the integer addition to build a composite PSCI or SBI parameter. Taking the context loss from either level is the fail-closed reading: a core state that keeps context composed with a cluster power-down does not keep it. Platform coordination needs no cross-CPU agreement in the kernel's idle path (§12.7 picks a state per CPU); OS-initiated mode would need the kernel to agree a cluster state across CPUs and to negotiate it through `_OSC` and PSCI, which no part of §26 asks for.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1849, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
