import DocKit

/// DocKit conversion of `TS-174` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-174 — deep/check-embedded.sh holds both the TarwinTimeDeep kernel object and the…", path: "tarwin/decisions/ts/ts-174-deep-check-embedded-sh-holds-both-the-tarwintimedeep-fb0d571e")
enum DecisionTS174DeepCheckEmbeddedShHoldsBothFB0D571E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `deep/check-embedded.sh` holds both the `TarwinTimeDeep` kernel object and the `TarwinTimeDeepCheck` instantiation object to the section 8.1 machine-code rules on every target: no unwind tables, and no floating-point or vector register in the aarch64 object compiled with general registers only and no stack protector.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Deep timekeeping is kernel code under the same section 8.1 rules as the clocks beneath it. The earlier embedded check proved context discipline, unsafe invariants, the recursion bound and no-allocation compilation, but an unwind frame or a vector register introduced by code generation would still have reached a kernel composition undetected. Checking the instantiation object as well as the module object is necessary because generic Embedded Swift operations are fully represented in machine code only after the check target instantiates them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3095, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
