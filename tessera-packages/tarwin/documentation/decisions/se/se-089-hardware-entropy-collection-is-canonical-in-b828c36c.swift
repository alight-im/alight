import DocKit

/// DocKit conversion of `SE-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-089 — Hardware entropy collection is canonical in TarwinRandomCore: a word source exposes…", path: "tarwin/decisions/se/se-089-hardware-entropy-collection-is-canonical-in-b828c36c")
enum DecisionSE089HardwareEntropyCollectionIsCanonicalInB828C36C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hardware entropy collection is canonical in `TarwinRandomCore`: a word source exposes only word, busy or failure; `fillHardwareEntropyWords` bounds all waiting; `HardwareEntropyHealth` applies the continuous repetition test across samples; and every incomplete output is volatile-zeroed before return. `fillHardwareEntropySample32` is the one translation from four 64-bit words to the kernel generator's 32-byte little-endian sample. `SecureElementHardwareEntropy` consumes the secure element's native whole-sample random command, health-checks all four words before release, erases the temporary sample on every path and latches command or entropy failure for that source. The hosted random service adapts its entropy instruction into the same canonical collector, preserving starvation as transient inside the existing draw budget while failure remains terminal.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 31 makes a freshly collected checked 32-byte hardware sample part of the one generator, but collectors were split across hosted and architecture-specific packages and each future architecture was positioned to duplicate bounded retry, sticky health failure, byte order and erasure differently. Duplication is not merely maintenance cost here: a partially filled sample, a forgotten health carry across samples or a retry after failure directly weakens the kernel stream. The secure element already exposes a bounded mailbox exchange and a 32-byte entropy command, so using that complete answer avoids buffering unconsumed secret bytes after a health rejection while retaining the same continuous test as word-at-a-time hardware. Tests: `HardwareEntropyTests` and existing hosted entropy starvation/failure tests.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3132, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
