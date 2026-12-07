import DocKit

/// DocKit conversion of `AA-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-022 — Kernel pointer-authentication keys are a single machine-wide per-boot set.", path: "tarwin/decisions/aa/aa-022-kernel-pointer-authentication-keys-are-a-single-machine-f2e4c6cc")
enum DecisionAA022KernelPointerAuthenticationKeysAreAF2E4C6CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel pointer-authentication keys are a single machine-wide per-boot set. The boot CPU's entry shim derives all ten key words from the Appendix A.1 TBIB entropy seed before any other kernel code: each output word combines two distinct seed words with a per-word nonzero separation constant (hexadecimal digits of pi) through the splitmix64 finalizer, and an all-zero seed is a fatal handoff. Keys are published in cache-line-aligned `tarwin_aarch64_pac_key_storage` in storage order APIA, APIB, APDA, APDB, APGA (low word first), and composition copies them into every secondary CPU's handoff because thread migration makes per-CPU keys impossible.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires PAC keys before any other kernel code but does not define their provenance. The TBIB seed is the only platform entropy reachable in the pre-MMU shim; direct extraction is impossible because five keys exceed the seed length, and the splitmix64 finalizer is a documented existing construction rather than invented cryptography. Key separation through distinct constants is sufficient because the seed is single-purpose input, and identical keys on every CPU are the only correct choice for migratable thread state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1482, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
