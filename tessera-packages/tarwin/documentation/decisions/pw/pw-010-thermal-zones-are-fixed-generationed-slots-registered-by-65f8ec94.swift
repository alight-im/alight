import DocKit

/// DocKit conversion of `PW-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-010 — Thermal zones are fixed generationed slots registered by an authenticated owner with…", path: "tarwin/decisions/pw/pw-010-thermal-zones-are-fixed-generationed-slots-registered-by-65f8ec94")
enum DecisionPW010ThermalZonesAreFixedGenerationedSlots65F8EC94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Thermal zones are fixed generationed slots registered by an authenticated owner with firmware-table/sensor-driver provenance, platform/skin role, strictly ordered thresholds and a per-zone Boot-time freshness window. Sample times may not move backwards. Evaluation follows live zones; skin zones count only on handheld hardware (including when docked), and missing, future, stale or incomplete applicable input selects Critical rather than being omitted. Owner teardown follows intrusive owner hash buckets rather than every live zone.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.4 says zones come from firmware tables and sensor drivers and that skin targets apply to handhelds, but not how heterogeneous sensor lifetimes and update rates are represented. Per-zone provenance and freshness keep a hot-plugged or stopped sensor from silently weakening the policy, while fail-closed evaluation preserves the hardware-protection requirement without trusting unauthenticated sensor ownership. Owner buckets keep sensor departure cost proportional to that owner and bucket collisions instead of unrelated zones.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1104, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
