import DocKit

/// DocKit conversion of `BO-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-054 — A raw tarboot payload drives the SoC's TPM 2.0 itself over its TIS FIFO window.", path: "tarwin/decisions/bo/bo-054-a-raw-tarboot-payload-drives-the-soc-s-1b31763a")
enum DecisionBO054ARawTarbootPayloadDrivesThe1B31763A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A raw `tarboot` payload drives the SoC's TPM 2.0 itself over its TIS FIFO window. It issues TPM2_Startup(CLEAR) and accepts success or TPM_RC_INITIALIZE (a chain that measured the payload already started the TPM). The protected slot object of BO-012 is NV index `0x01505401` and the anti-rollback counter is NV index `0x01505402`, both platform-created with the exact public areas the readers check; their SHA-256 Names are computed from those public areas (`tpmNVIndexName`), not stored. The slot index authValue and the platform authorization are empty while `tarboot` runs. Once the kernel is installed and the counter advanced, `tarboot` replaces the platform authorization with 32 bytes from TPM2_GetRandom that it keeps nowhere (`lockSoCPlatformHierarchy`), and refuses to enter the kernel if that fails. `tarboot` owns the event log: a Spec ID Event03 header declaring the single SHA-256 bank, then one EV_IPL event for PCR 8 (boot set) and one for PCR 9 (boot configuration), 205 bytes in all (`beginSoCEventLog`, `measureSoCBootSet`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.4 requires PCR 8 and 9 extensions and a TCG event log, and section 6.5 a protected variable and monotonic counter, but on a SoC chain there is no firmware TCG protocol to call and the spec names no indices. Fixed indices with fixed public areas make the Names constants any party can recompute, so nothing device-specific has to be enrolled or passed through the device tree, which continues on to the kernel and must hold no secret. Platform authorization is empty until the last platform-stage component changes it; `tarboot` is that component on a SoC chain. Accepting TPM_RC_INITIALIZE lets one payload serve chains that do and do not measure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1741, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
