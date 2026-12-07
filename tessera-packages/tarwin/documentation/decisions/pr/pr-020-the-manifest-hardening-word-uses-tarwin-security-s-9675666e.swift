import DocKit

/// DocKit conversion of `PR-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-020 — The manifest hardening word uses tarwin-security's architecture-independent KernelHardening outcome bits.", path: "tarwin/decisions/pr/pr-020-the-manifest-hardening-word-uses-tarwin-security-s-9675666e")
enum DecisionPR020TheManifestHardeningWordUsesTarwin9675666E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The manifest hardening word uses tarwin-security's architecture-independent `KernelHardening` outcome bits. It is valid only when every mandatory §25.2 outcome for the probe target is present, no unassigned bit is present, and no architecturally impossible outcome is present: AArch64 requires code-pointer authentication and may also report memory tagging or quarantine, while x64/rv64 require quarantine and reject the AArch64-only code-pointer/tagging outcomes. The compile-service composition uses the feature-complete `requiredWord` helper, which delegates optional-hardware inclusion such as AArch64 MTE to `requiredKernelHardening`; attachment continues to require exact equality with the running kernel's complete word.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires compilation under the kernel profile's hardening but does not define the hardening word's semantics. Reusing the single §25.2 outcome ownership prevents probe-specific bit drift. A probe executes kernel code, so missing mandatory kernel hardening is never a valid probe variant; exact attachment equality keeps an optional-hardware mismatch fail-closed without making optional hardware mandatory on machines that lack it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 351, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
