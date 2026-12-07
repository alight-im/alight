import DocKit

/// DocKit conversion of `AR-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-044 — Every function of tarwin-arch-aarch64 is @AnyContext (decision KC-020's spelling), and…", path: "tarwin/decisions/ar/ar-044-every-function-of-tarwin-arch-aarch64-is-anycontext-f09e151c")
enum DecisionAR044EveryFunctionOfTarwinArchAarch64F09E151C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every function of `tarwin-arch-aarch64` is `@AnyContext` (decision KC-020's spelling), and each assembly routine's context is stated on its Swift `@_extern(c)` declaration rather than in an annotation file. The three types that keep an unsafe buffer (`ArmTrapFrame`, `ArmGICLPIConfigurationTable`, the private stage-one root) are `@safe`: their `@unsafe` initializers take the caller's ownership and lifetime promise once, and every later access is bounds-checked against the buffer the initializer validated, with the invariant stated at the access.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The architecture layer is what interrupt and exception entry, the context switch and lock implementations run on, so nothing in it may block; the kernel profile check confirms that no function in it reaches sleeping code. An `Entry.S` routine is reachable from Swift only through its one declaration, so the declaration is where a reader and the check both find its context, and a routine with no declaration cannot be called at all. `@safe` puts the proof obligation at the one place the buffer enters the type instead of spreading `@unsafe` over every caller of a bounds-checked accessor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1731, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
