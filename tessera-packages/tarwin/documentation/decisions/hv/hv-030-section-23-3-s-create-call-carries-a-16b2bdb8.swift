import DocKit

/// DocKit conversion of `HV-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-030 — Section 23.3's create call carries a CPU feature word that the spec leaves to each…", path: "tarwin/decisions/hv/hv-030-section-23-3-s-create-call-carries-a-16b2bdb8")
enum DecisionHV030Section233SCreateCall16B2BDB8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 23.3's create call carries a CPU feature word that the spec leaves to each architecture (HV-005), and section 24.2 has the VMM select a guest's features from the host's; for x64 the word had no meaning and a guest was shown every feature of the processor whatever it carried. The x64 word is now a set of feature groups (`X64GuestFeatures`): SSE4 (SSE3, SSSE3, SSE4.1, SSE4.2, POPCNT, CMPXCHG16B, LAHF/SAHF), AES (with PCLMULQDQ), AVX (with FMA and F16C, and the YMM state), AVX2 (with BMI1, BMI2, LZCNT and MOVBE; needs AVX), AVX-512 (every AVX-512 subset and its three state components; needs AVX2) and SHA. A word naming an unknown group or a group without the one it needs is `invalidArgument`; one naming a group the processors lack is `unsupported` (`X64GuestFeatures.admit`). A guest is shown the CPUID bits of the groups it was created with and of nothing they exclude (VAES, VPCLMULQDQ, AVX-VNNI and the like go with the group their encoding needs), CPUID leaf 0xD describes only the state its groups have, and XSETBV to a state component of a withheld group raises #GP as on a processor without it. Everything no group names (the x86-64 baseline, and what the kernel already decides by its own rules) is presented as before. The word 0 is the base instruction set alone, where it used to be everything.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Groups, not one bit a CPUID flag, keep the word small and every admitted word consistent: no guest can be given AVX2 without the state AVX needs. Instructions of a withheld group that need no state of their own (AES, SHA, AVX2 over AVX) still execute if a guest ignores CPUID, because the processor has no control to trap them; what is withheld is what a well-formed guest reads and the state it can enable, which is also what a destination host must have for the guest to move there.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1580, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
