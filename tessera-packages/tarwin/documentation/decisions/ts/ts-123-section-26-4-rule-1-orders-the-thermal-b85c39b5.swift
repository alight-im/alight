import DocKit

/// DocKit conversion of `TS-123` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-123 — Section 26.4 rule 1 orders the thermal policy (cap cluster frequencies, then restrict…", path: "tarwin/decisions/ts/ts-123-section-26-4-rule-1-orders-the-thermal-b85c39b5")
enum DecisionTS123Section264Rule1OrdersB85C39B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 26.4 rule 1 orders the thermal policy (cap cluster frequencies, then restrict `Background` and `Utility`, then cap `UserInitiated`) and section 12.7 rule 1 has the scheduler choose the frequency under that cap, but neither says what joins the power package's zones to the scheduler's pass, nor what happens when the frequency cap cannot be kept. `ClusterThermalFrequency` (`tarwin-sched/hosted/Sources/TarwinSchedHosted/ThermalFrequency.swift`) holds one cluster's `ClusterGovernor` (tarwin-power) and `ClusterFrequencyControl`: a pass gives the zones' evaluation to the governor, whose actuator is the ceiling itself, and runs `runClusterFrequencyPass` under `maximumHz`, so the frequency hardware is asked in one place. The step reports whether the ceiling was kept: not when every usable point is above it, when the table has no point, or when the hardware refused and the point it last accepted is above the ceiling or unknown. When it was not kept the class caps returned are those of the next step of the order (Fair gives Serious's, Serious gives Critical's); Nominal takes no step, its ceiling being the cluster's own maximum. The type sits in the hosted composition package because tarwin-power depends on tarwin-sched; it is generic over the machine and the hardware.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Before this the governor's `maximumHz` reached a frequency choice only in the conformance guest, and nothing joined a zone to the pass that asks hardware. Giving the governor the hardware as its actuator would ask the hardware twice per pass, once for a maximum and once for a point. A refused request leaves the cluster running hot at its old point; waiting for the zone to reach the next band before restricting work would leave the cap unenforced for as long as the hardware refuses, and the rule's order says what comes next.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2458, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
