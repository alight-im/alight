import DocKit

/// DocKit conversion of `HV-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-037 — rv64 nested stage-one memory extensions are explicit feature evidence in the packed…", path: "tarwin/decisions/hv/hv-037-rv64-nested-stage-one-memory-extensions-are-explicit-8e864e04")
enum DecisionHV037Rv64NestedStageOneMemoryExtensions8E864E04 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 nested stage-one memory extensions are explicit feature evidence in the packed stage-one description: bit 19 exposes Svnapot, bit 20 Svpbmt and bit 21 Svrsw60t59b; every higher bit remains reserved. Without evidence the N bit, every nonzero PBMT field and PTE bits 60...59 are reserved. Svnapot admits only the architectural 64 KiB leaf shape at the 4 KiB level and substitutes the low virtual page-number bits exactly; wrong shapes remain reserved. With Svpbmt, PBMT values 1 and 2 are metadata that do not change translation while value 3 remains reserved. With Svrsw60t59b, bits 60...59 are supervisor-software state in every PTE and are ignored by translation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Optional RISC-V memory encodings change the meaning of bits that are reserved without the extension, so a walker cannot infer them from a nonzero field. Evidence-gating keeps version-one nested control fail-closed while allowing a guest hypervisor that truthfully exposes the extensions to use their architectural encodings. PBMT memory-type interpretation remains machine behavior outside this nested address walker; it is deliberately not physical-address bits or permission evidence. Tests: `WalkerTests` packed-description round trips, reserved-bit refusals, Svnapot replication and wrong shapes, PBMT metadata/reserved outcomes and Svrsw table/leaf behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 12, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
