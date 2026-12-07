import DocKit

/// DocKit conversion of `PW-159` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-159 — deviceTreeFrequencyClusters forms the fixed tables ClusterFrequencyActuator takes from…", path: "tarwin/decisions/pw/pw-159-devicetreefrequencyclusters-forms-the-fixed-tables-de9c9ad4")
enum DecisionPW159DevicetreefrequencyclustersFormsTheFixedTablesDE9C9AD4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `deviceTreeFrequencyClusters` forms the fixed tables `ClusterFrequencyActuator` takes from the decoded devicetree operating points. Every CPU naming an `opp-shared` table joins one compact cluster. The binding proves those CPUs switch DVFS state together but says nothing about whether their control interface is one shared write, so the cluster is conservatively coordinated `.everyCPU`; a composition with separate firmware evidence of a shared write can narrow that when such evidence is represented. A table without `opp-shared` is shared only as data, so each CPU naming it receives its own cluster while reusing the same copied control-point slice. Control points are compacted once per used table in first-use order, never once per CPU. A CPU with no table, or whose table has any point without `opp-level`, is left at the actuator's no-cluster word rather than given an invented control. Formation is two linear passes over caller-pinned initialized scratch: the first validates every CPU/table reference, exact point slice, nonzero strictly ascending frequency and output capacity before any output write; the second copies levels and writes clusters in CPU order. Measured with one independent one-point cluster per CPU, formation stays proportional from 64 to 4,096 CPUs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PW-158 supplied honest control values for individual operating-point slices, but the actuator also needs compact cluster numbering, per-CPU cluster mapping and deduplicated control-point storage. Every boot composition deriving those by hand could easily mistake a shared table for a shared clock, duplicate large point tables once per CPU, or invent controls for operating-point tables that do not provide firmware levels. `opp-shared` is the binding's evidence that the users of one table switch together, while its absence means only that they reuse the same operating data. It is grouping evidence, not write-count evidence, so assuming `.anyCPU` from it could leave member request registers unwritten and a thermal ceiling unenforced. Keeping those semantics in the firmware decoder makes the actuator input exact and keeps formation allocation-free. Leaving a level-less table undriven is fail-closed rather than malformed: `opp-level` is optional in the binding, and direct-register or firmware-managed machines may omit it, but no frequency may be requested through a control value the tree did not state. Rejected alternatives: Treating `opp-shared` as proof of a single control write (rejected: the binding states shared DVFS effects, not the control interface). Treating every shared table as one clock domain (rejected: without `opp-shared` the binding does not say the CPUs switch together). Copying control points once per CPU (rejected: memory and boot cost grow with CPUs squared on machines whose CPUs share tables). Renumbering or inferring controls for level-less tables (rejected: PW-158 reserves the control value to firmware). Failing the whole machine because one table is level-less (rejected: the property is optional and the actuator already represents undriven CPUs). Validating while writing (rejected: a late inconsistency would leave partial cluster and control tables indistinguishable from initialized output).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 42, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
