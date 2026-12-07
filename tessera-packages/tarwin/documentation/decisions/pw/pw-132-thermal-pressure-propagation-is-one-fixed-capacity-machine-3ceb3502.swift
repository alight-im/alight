import DocKit

/// DocKit conversion of `PW-132` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-132 — Thermal-pressure propagation is one fixed-capacity machine step in TarwinThermal: the…", path: "tarwin/decisions/pw/pw-132-thermal-pressure-propagation-is-one-fixed-capacity-machine-3ceb3502")
enum DecisionPW132ThermalPressurePropagationIsOneFixed3CEB3502 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Thermal-pressure propagation is one fixed-capacity machine step in `TarwinThermal`: the table programs every compactly numbered frequency cluster before it installs scheduler enforcement, requires positive frequency evidence rather than treating a successful register-write request as proof that the ceiling is in force, refreshes that evidence per cluster when hardware later answers, and keeps the fail-closed visible measured band separate from the stricter internal enforcement band. System-channel fan-out is a pending ring published under thermal serialization and drained in bounded batches where channel writes are allowed; only the newest pressure state is retried, and the exact `thermalChanged` event remains a version-1 32-byte wire record. `thermal/check-profile.sh` holds this join to the non-allocating Embedded Swift object profile on aarch64, x64 and rv64.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.4 requires frequency intervention before class restriction, but the order is not observable at one CPU's governor: a composition that programs clusters one at a time and immediately installs enforcement can deny slices while another cluster is still uncapped. Separating programming and enforcement makes the machine-wide order explicit without making a cross-CPU lock part of the scheduler object. Positive evidence is required because an actuator can accept a request yet have a remote CPU refuse or fail to reach the operating point; treating publication as enforcement would falsely keep work unrestricted. Channel sends cannot run inside the thermal serialization because they may contend with unrelated service state, while publication cannot allocate or wait. The compile gate is needed because this package sits directly on the kernel thermal/timer path and is otherwise easy to regress through Foundation or allocating collection use.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3119, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
