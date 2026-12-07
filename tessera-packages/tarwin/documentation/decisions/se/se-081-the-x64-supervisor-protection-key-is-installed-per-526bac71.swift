import DocKit

/// DocKit conversion of `SE-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-081 — The x64 supervisor protection key is installed per CPU before user code runs through…", path: "tarwin/decisions/se/se-081-the-x64-supervisor-protection-key-is-installed-per-526bac71")
enum DecisionSE081TheX64SupervisorProtectionKeyIs526BAC71 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 supervisor protection key is installed per CPU before user code runs through `X64ProtectionKey.install`: the calling CPU is proved to belong to the port, interrupts are masked and restored exactly, CR4.PKS is set and read back when clear, and only then IA32_PKRS closes the gate key's write-disable pair while preserving every other key's pair. IA32_PKRS is inaccessible while CR4.PKS is clear, so the control bit necessarily comes first; the bounded open window is confined to that CPU's boot initialization, and a false control-register or key-close proof is security-initialization failure rather than a degraded CPU admission. The security execution probe no longer sets CR4.PKS in its assembly boot path: it activates key 1 through `install`, proves the control bit and write-disable pair, then runs the full `KeyedProtectedMemoryPort` lifetime.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.2 requires PKS where present but does not fix the activation order or the exact failure behavior. Enabling the mechanism without closing the gate key would leave protected data writable, while touching IA32_PKRS before CR4.PKS is architecturally invalid. Keeping interrupts masked across the ordered pair and failing admission on any failed proof makes the transition exact without weakening the writer window's preservation of unrelated key state. Tests: `tests/SecurityExecutionProbe` x64 key rows; compile coverage in `ports/check-embedded.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 186, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
