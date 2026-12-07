import DocKit

/// DocKit conversion of `SE-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-051 — bootSpeculationAdmission admits a machine for section 25.8 in one pass over every CPU's…", path: "tarwin/decisions/se/se-051-bootspeculationadmission-admits-a-machine-for-section-25-8-a98815a2")
enum DecisionSE051BootspeculationadmissionAdmitsAMachineForSectionA98815A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `bootSpeculationAdmission` admits a machine for section 25.8 in one pass over every CPU's identity and the mitigation classes its bring-up reports active: no CPUs, a table of another train, a CPU of another architecture, a model without a row or a CPU short of its row refuses the whole machine. It returns the two things the scheduler owes the machine, the process predictor barrier and core scheduling, each required machine-wide as soon as one CPU's row requires it. A CPU with the same identity as the one before it reuses that row.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 says the kernel applies the mitigations each CPU needs, and section 5.1 makes one unsupported core an unsupported machine, but only the per-CPU check existed and nothing combined it across cores. Threads migrate, so tracking a barrier or sibling rule per core would need the scheduler to know each core's row at every switch; the union is never weaker and costs nothing on machines of one model. The reuse keeps admission of a many-core machine at one table search per run of equal cores.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2388, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
