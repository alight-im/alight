import DocKit

/// DocKit conversion of `PW-160` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-160 — acpiFrequencyClusters forms the fixed tables ClusterFrequencyActuator takes from…", path: "tarwin/decisions/pw/pw-160-acpifrequencyclusters-forms-the-fixed-tables-d7fdf8b6")
enum DecisionPW160AcpifrequencyclustersFormsTheFixedTablesD7FDF8B6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `acpiFrequencyClusters` forms the fixed tables `ClusterFrequencyActuator` takes from decoded ACPI `_PSS`/`_PSD` evidence. The processors of one `_PSD` domain join one compact cluster only when their decoded `_PSS` slice is the same and their domain entries agree; `SW_ANY` is the actuator's `.anyCPU`, while `SW_ALL`, `HW_ALL` and no domain require `.everyCPU`. A processor with no domain receives an independent cluster even when its immutable `_PSS` data deduplicates with another processor's, because shared state data is not evidence that the processors switch together. Distinct state slices are copied once into the control-point table and shared by whichever clusters use them. A processor without `_PSS` or `_PCT` control is left at the actuator's no-cluster word, and a collaborative-only `_CPC` processor is not given invented P-state controls. Formation validates state ranges, maximum-frequency evidence, strictly ascending nonzero frequencies, point-count width, domain consistency and output capacity before any output write; measured formation stays proportional from 64 to 4,096 independent CPUs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-097 through PW-100 built the actuator and architecture ports, and `acpiFrequencyControlPoints` converted one processor's states, but no owned boot step turned ACPI's domain evidence into the actuator's cluster, CPU-cluster and deduplicated control-point tables. `_PSD` is grouping and write-count evidence while `_PSS` is control evidence; confusing deduplicated `_PSS` data for a clock domain, splitting a real domain, duplicating control memory per processor or inventing controls for CPPC-only processors would all make frequency enforcement dishonest. Tests: `AcpiFrequencyControlTests` domain formation and 64/4,096-CPU scaling.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 41, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
