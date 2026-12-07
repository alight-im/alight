import DocKit

/// DocKit conversion of `EX-190` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-190 — Random.fill has one kernel provider, tarwin-security/random's seed-form RandomCalls…", path: "tarwin/decisions/ex/ex-190-random-fill-has-one-kernel-provider-tarwin-security-425b15ba")
enum DecisionEX190RandomFillHasOneKernelProvider425B15BA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Random.fill` has one kernel provider, `tarwin-security/random`'s seed-form `RandomCalls` (one user word naming a 32-byte seed buffer, with the reseed epoch in the result words). The legacy arbitrary-length provider is removed from `TarwinKernelCalls`; a composition must not be offered two incompatible decoders for one train number.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §10.4 and §31 put bulk random output in per-thread generators and enter the kernel only to seed one; LT-005 fixes the one-word seed ABI. The two-word arbitrary-length provider contradicted that ABI, so a router composing both providers would hide the call as a duplicate and composing the wrong one would misread every LibTessera call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 980, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
