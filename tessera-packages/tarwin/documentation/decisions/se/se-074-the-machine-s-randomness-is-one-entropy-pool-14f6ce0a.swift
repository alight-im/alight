import DocKit

/// DocKit conversion of `SE-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-074 — The machine's randomness is one entropy pool, KernelEntropyPool of…", path: "tarwin/decisions/se/se-074-the-machine-s-randomness-is-one-entropy-pool-14f6ce0a")
enum DecisionSE074TheMachineSRandomnessIsOne14F6CE0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The machine's randomness is one entropy pool, `KernelEntropyPool` of `tarwin-security/Sources/TarwinSecurity/KernelRandomness.swift`: an HMAC-DRBG over SHA-256 in the shape of NIST SP 800-90A revision 1 with a 32-byte key and a 32-byte chaining value, fed only through `absorb`, whose keyed rewrite mixes new input into the running state so absorbing can only add entropy and never destroy it. No output exists before at least 32 input bytes have been absorbed in total, counted by length rather than estimate; before that every draw is refused exactly and writes nothing, as is any single request over 65,536 bytes, the SP 800-90A per-request bound, while an empty draw succeeds trivially in any state because no byte leaves the pool. Every draw rewrites the key and chaining value afterwards, so the state that produced any output no longer exists once it is served. Hosted on macOS, Linux or Windows the security service seeds the pool through `hostedEntropyAbsorb` (`tarwin-security/Sources/TarwinSecurityService/HostedEntropy.swift`) from the platform's own cryptographic random source; on a booted Tarwin the seed material comes from the hardware entropy sources of section 5 through the same absorb entry point.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.7 and the consumers of randomness across sections 7.6 and 25 presume a kernel random source but nowhere fix its construction, its seeding threshold or its refusal behavior. The DRBG shape is the standardized one whose every step is already in the kernel's cryptographic inventory, so no new primitive is admitted; the count-by-length threshold is conservative because absorbed bytes are never credited with entropy the platform cannot prove; counting rewrite-per-draw gives backtracking resistance without any extra mechanism. Tests: `KernelEntropyPoolTests` (against independently derived HMAC-DRBG vectors).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 249, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
