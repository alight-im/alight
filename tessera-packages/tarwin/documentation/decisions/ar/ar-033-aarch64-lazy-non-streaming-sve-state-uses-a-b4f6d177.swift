import DocKit

/// DocKit conversion of `AR-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-033 — AArch64 lazy non-streaming SVE state uses a dynamic private image independent of…", path: "tarwin/decisions/ar/ar-033-aarch64-lazy-non-streaming-sve-state-uses-a-b4f6d177")
enum DecisionAR033Aarch64LazyNonStreamingSveStateB4F6D177 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AArch64 lazy non-streaming SVE state uses a dynamic private image independent of machine-context and trap-frame images: an eight-byte vector-length-in-bytes header, 56 zero reserved bytes, z0...z31 at byte 64, then p0...p15 and FFR, for `64+32*vl+17*(vl/8)` bytes. Save publishes the length header only after all register bytes; restore requires the current `rdvl`, complete extent and zero reserved header. FPCR/FPSR and the low 128 bits remain eager ordinary machine-frame state, while streaming-mode z/p state and SVCR/ZA/ZT remain SME composition state. The assembly primitive performs only alignment, length, extent and architectural copying; first-use admission, switch-mask membership, interrupt exclusion and lane ownership remain scheduler composition obligations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 makes SVE lazy per thread but does not define a storage image. Because vector length is implementation-dependent, a fixed maximum or compile-time layout would either waste per-thread memory or falsely claim one machine width. Carrying the length with reserved-zero validation makes migration or composition misuse fail closed rather than truncating state, and keeping SME state separate prevents the same registers from being reinterpreted across streaming-mode transitions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1542, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
