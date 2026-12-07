import DocKit

/// DocKit conversion of `IM-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-014 — The stack protector's guard and the startup-range draws come from ChaCha streams keyed…", path: "tarwin/decisions/im/im-014-the-stack-protector-s-guard-and-the-startup-8e3c6b09")
enum DecisionIM014TheStackProtectorSGuardAnd8E3C6B09 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The stack protector's guard and the startup-range draws come from ChaCha streams keyed by BLAKE3 derivations of the TBIB's 64-byte seed under the contexts `Tarwin 1.0 kernel stack guard` and `Tarwin 1.0 kernel startup ranges`; the guard's low byte is zero. The direct map covers physical memory up to the end of the memory map rounded to its granule; the allocator window reservation is four times that (at least 16 GiB, at most a quarter of its window), per-CPU areas 2^36 and kernel stacks 2^38 bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.6 names the platform entropy source but no derivation, and gives no sizes for the ranges. Separate derivation contexts keep the guard and the layout independent of each other and of every later consumer of the seed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2257, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
