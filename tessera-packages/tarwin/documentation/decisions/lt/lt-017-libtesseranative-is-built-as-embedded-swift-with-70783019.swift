import DocKit

/// DocKit conversion of `LT-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-017 — LibTesseraNative is built as Embedded Swift with allocation forbidden (-no-allocations)…", path: "tarwin/decisions/lt/lt-017-libtesseranative-is-built-as-embedded-swift-with-70783019")
enum DecisionLT017LibtesseranativeIsBuiltAsEmbeddedSwift70783019 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        LibTesseraNative is built as Embedded Swift with allocation forbidden (`-no-allocations`) on the three kernel targets. Fixed records the kernel fills or reads are scratch in the calling frame (256 bytes; `Process.launch`, whose record ends in up to 256 initial handles, has its own 4160-byte frame), option sets are built from raw values rather than array literals, and `libtessera/Tests/check-embedded.sh` compiles every method for `NativeHardwareGate` under that profile.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §31 makes LibTessera the code under every native program, including ones that run before any allocator exists (the first process, thread entry, the random and time fast paths). A size known only at run time makes the compiler's temporary allocation fall back to the heap, and an option-set array literal builds array storage; both are invisible on a host build, so the check compiles the specialised surface rather than trusting review.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2189, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
