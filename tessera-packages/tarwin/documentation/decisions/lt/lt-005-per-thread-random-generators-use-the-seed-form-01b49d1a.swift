import DocKit

/// DocKit conversion of `LT-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-005 — Per-thread random generators use the seed form of Random.fill (one word: a 32-byte seed…", path: "tarwin/decisions/lt/lt-005-per-thread-random-generators-use-the-seed-form-01b49d1a")
enum DecisionLT005PerThreadRandomGeneratorsUseThe01B49D1A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Per-thread random generators use the seed form of `Random.fill` (one word: a 32-byte seed buffer, answering the reseed epoch) through the existing native random backend, and reseed when the kernel's epoch changes; on failure the caller's buffer is zeroed and the error returned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §31 requires per-thread generators reseeded on a virtual-machine generation change. The seed form keeps bulk output out of the kernel; a failed fill must never leave bytes that look random.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2177, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
