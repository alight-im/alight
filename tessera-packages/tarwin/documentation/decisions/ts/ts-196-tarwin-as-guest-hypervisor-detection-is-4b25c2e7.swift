import DocKit

/// DocKit conversion of `TS-196` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-196 — Tarwin-as-guest hypervisor detection is ParavirtualHypervisor in TarwinTime, with the…", path: "tarwin/decisions/ts/ts-196-tarwin-as-guest-hypervisor-detection-is-4b25c2e7")
enum DecisionTS196TarwinAsGuestHypervisorDetectionIs4B25C2E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Tarwin-as-guest hypervisor detection is `ParavirtualHypervisor` in `TarwinTime`, with the guest ABI numbers in `ParavirtualGuestABI`. x64 requires CPUID leaf 1's hypervisor bit, recognizes Tarwin's signature at the architecture base, and scans the whole bounded 256-block KVM-compatible interface range for a signature whose maximum leaf covers the feature leaf; aarch64 requires SMCCC 1.1 and proves PV_TIME through architecture discovery plus the PV_TIME query, with kick/yield only when the Tarwin vendor UID matches; rv64 interprets exactly the probed SBI STA and Tarwin extensions once VS-mode already proves virtualization. Absence of evidence selects architectural or spin fallbacks rather than probing records or calls anyway.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.7 begins with detecting the hypervisor, but the only detection implementation lived in `tarwin-hv`, the hosting package a guest kernel cannot depend on, so TS-193's clock and TS-194's steal-time readers still had no correct low-level way to learn whether their records existed. Detection belongs beneath the clock, accounting and lock consumers beside those readers. The x64 scan is fixed at boot because interface blocks may be stacked, while accepting a signature without its feature leaf would manufacture absent facilities; on aarch64 assuming PV_TIME from SMCCC alone would make an unsupported HVC look like corruption rather than absence. Tests: `ParavirtualHypervisorTests` Tarwin/foreign/stacked/malformed/bounded x64 cases, SMCCC presence, absence and version refusal, and exact rv64 extension interpretation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 30, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
