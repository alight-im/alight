import DocKit

/// DocKit conversion of `AR-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-038 — Tarwin's aarch64 PSCI client admits only an SMC conduit at the EL2 host boundary and…", path: "tarwin/decisions/ar/ar-038-tarwin-s-aarch64-psci-client-admits-only-an-b0a594d4")
enum DecisionAR038TarwinSAarch64PsciClientAdmitsB0A594D4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Tarwin's aarch64 PSCI client admits only an SMC conduit at the EL2 host boundary and requires PSCI 1.1 or later before any CPU power operation. PSCI return decoding is width-exact under PSCI §5.2.2: an SMC32 result is a signed or unsigned 32-bit W0 value with zero upper x0 bits, while an SMC64 negative error is the complete sign-extended 64-bit x0 value. Status operations accept only zero or a negative architectural error in their own width, AFFINITY_INFO admits exactly ON/OFF/ON_PENDING, and PSCI_FEATURES — itself an SMC32 result even when querying an SMC64 function — distinguishes NOT_SUPPORTED from other failures while preserving nonnegative implementation bits. CPU_ON/AFFINITY_INFO use their 64-bit function IDs because affinity and entry operands can exceed 32 bits. A successful CPU_OFF never returns; if broken firmware returns success or malformed positive evidence, the powering-down CPU parks in WFI rather than resuming through a missing transition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 mandates PSCI 1.1 but does not choose response validation or the host conduit. HVC is the architectural guest/lower-level call into a hypervisor; Tarwin itself executes as the EL2 host, so treating HVC as equivalent would admit a machine that cannot actually control CPUs in Tarwin's required regime. Width-exact signed decoding is necessary because positive AFFINITY_INFO states share the same register as negative errors and because treating a 32-bit zero-extended negative word as an SMC64 error would turn a positive malformed response into failure evidence; fail-closed malformed responses prevent firmware corruption from being read as a newer interface, an invented CPU state or successful power control.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1685, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
