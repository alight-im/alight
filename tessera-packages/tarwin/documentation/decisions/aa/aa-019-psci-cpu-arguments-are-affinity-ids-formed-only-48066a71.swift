import DocKit

/// DocKit conversion of `AA-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-019 — PSCI CPU arguments are affinity IDs formed only from MPIDR Aff0 through Aff3 (raw &…", path: "tarwin/decisions/aa/aa-019-psci-cpu-arguments-are-affinity-ids-formed-only-48066a71")
enum DecisionAA019PsciCpuArgumentsAreAffinityIds48066A71 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PSCI CPU arguments are affinity IDs formed only from MPIDR Aff0 through Aff3 (`raw & 0x000000ff00ffffff`), never raw MPIDR_EL1 values. Architecture entry passes raw MPIDR_EL1 to secondary bootstrap so topology code retains all hardware evidence, while PSCI wrappers validate and use only the affinity encoding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PSCI's CPU_ON and CPU_OFF operands carry affinity fields, whereas MPIDR_EL1 contains additional control or implementation state. Section 6.7 does not define the conversion; making it explicit prevents a CPU read from hardware from being rejected or misencoded when passed back to firmware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1479, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
