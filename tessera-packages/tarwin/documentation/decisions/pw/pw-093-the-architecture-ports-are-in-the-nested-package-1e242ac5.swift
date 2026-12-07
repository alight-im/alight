import DocKit

/// DocKit conversion of `PW-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-093 — The architecture ports are in the nested package tarwin-power/power-ports…", path: "tarwin/decisions/pw/pw-093-the-architecture-ports-are-in-the-nested-package-1e242ac5")
enum DecisionPW093TheArchitecturePortsAreInThe1E242AC5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The architecture ports are in the nested package `tarwin-power/power-ports` (`TarwinPowerPorts`): `ArmIdlePort` (WFI, PSCI `CPU_SUSPEND`), `RvIdlePort` (WFI, SBI `hart_suspend`) and `X64IdlePort` (MONITOR/MWAIT). What each admits and how it reads the architecture's answer are free functions compiled hosted as well. A firmware error or a malformed firmware answer is `rejected`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinPower does not depend on the architecture packages and they do not depend on it. The folder is not named `ports` because SwiftPM names a local package by its folder and two other packages already have a `ports`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1877, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
