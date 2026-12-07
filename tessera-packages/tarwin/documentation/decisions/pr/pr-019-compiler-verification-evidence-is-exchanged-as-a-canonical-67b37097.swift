import DocKit

/// DocKit conversion of `PR-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-019 — Compiler verification evidence is exchanged as a canonical train-private TPVF binary…", path: "tarwin/decisions/pr/pr-019-compiler-verification-evidence-is-exchanged-as-a-canonical-67b37097")
enum DecisionPR019CompilerVerificationEvidenceIsExchangedAs67B37097 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compiler verification evidence is exchanged as a canonical train-private `TPVF` binary artifact, not as Swift values or textual data: a 16-byte versioned header followed by fixed 40-byte postorder term records, with little-endian operands, all reserved fields zero, at most one million terms and no trailing bytes. Forbidden Embedded Swift constructs have explicit term opcodes so decoding succeeds and the verifier reports the profile escape; malformed containers, reserved bytes, unknown opcodes or hidden operands are invalid evidence. Signed-index terms that cannot be represented as nonnegative canonical operands are rejected before the first output byte. The compile/sign pipeline accepts this artifact only as evidence input, re-analyzes every decoded term and exposes no image, signature or signing oracle when decoding fails.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 requires the compiler to prove the worst case over structured control flow but does not define how compiler analysis crosses a service/package boundary. Passing Swift enum values would make acceptance depend on in-process object construction and could hide malformed evidence inside unchecked operands; a canonical fixed binary form makes length, operand width and reserved metadata exact. Keeping forbidden constructs representable preserves precise verifier diagnostics, while treating the artifact only as input to a fresh analysis prevents the compiler output itself from becoming authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 350, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
