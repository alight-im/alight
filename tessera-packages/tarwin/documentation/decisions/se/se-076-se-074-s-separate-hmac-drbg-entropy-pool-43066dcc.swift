import DocKit

/// DocKit conversion of `SE-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-076 — SE-074's separate HMAC-DRBG entropy pool and hosted platform seeding are withdrawn.", path: "tarwin/decisions/se/se-076-se-074-s-separate-hmac-drbg-entropy-pool-43066dcc")
enum DecisionSE076Se074SSeparateHmacDrbg43066DCC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        SE-074's separate HMAC-DRBG entropy pool and hosted platform seeding are withdrawn. Tarwin has exactly one kernel random generator: the ChaCha20 `KernelRandom` of `tarwin-security/random`, seeded from the protected 64-byte boot seed and fresh checked hardware entropy, reseeded continuously and tied to trusted virtual-machine generation evidence. Kernel users draw through `KernelRandom` or keyring callbacks; neither `TarwinSecurity` nor `TarwinSecurityService` exposes a second output-producing randomness state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 31 fixes the kernel random mechanism as a ChaCha20 generator seeded from the hardware source and boot seed, while SE-038 and the random package already supply its erasure, reseed, snapshot and user-seeding rules. Keeping the unreferenced SE-074 implementation produced a second machine-randomness contract, and its hosted path bypassed the hardware entropy instruction's bounded collection, continuous health test and generation evidence. Removing the dead implementation before it gains callers preserves one authoritative failure and erasure behaviour; canonical coverage remains `RandomTests`, `RandomCallTests`, `HostedRandomTests` and the hosted boot-entropy evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 230, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
