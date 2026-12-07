import DocKit

/// DocKit conversion of `SE-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-086 — The booted machine's kernel security state is admitted exactly once, by…", path: "tarwin/decisions/se/se-086-the-booted-machine-s-kernel-security-state-is-29998821")
enum DecisionSE086TheBootedMachineSKernelSecurity29998821 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The booted machine's kernel security state is admitted exactly once, by `KernelSecurityBoot` of `tarwin-security/Sources/TarwinSecurity/KernelSecurityBoot.swift`, in one fixed order: the boot-information security byte is decoded first, so malformed boot-chain evidence is refused before any CPU evidence is evaluated; the address-randomization surfaces and the all-or-nothing hardening proof follow; train-bound speculation admission is the last evidence evaluation; the kernel keyring over caller-pinned storage is constructed only after every admission has passed. Hardening and speculation evidence arrays must describe one processor population, so unequal counts refuse as a kernel composition error rather than admitting two halves of different machines. Every refusal is nil with nothing written into the keyring storage, matching the write-nothing failure behavior of each composed mechanism.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.1 rule 3 requires every security feature enabled on every CPU before user code runs and section 25.8 requires the train-versioned mitigation decision, but nothing fixes the order in which the boot evaluates these evidences against each other or what a partial evaluation leaves behind. One composition root keeps the kernel image from re-opening the ordering question at every call site, and constructing the keyring last means a refused boot cannot leave half-initialized key object storage behind for a later retry to mistake for state. Tests: `KernelSecurityBootTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 142, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
