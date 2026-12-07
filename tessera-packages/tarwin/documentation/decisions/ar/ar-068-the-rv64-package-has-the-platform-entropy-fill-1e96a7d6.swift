import DocKit

/// DocKit conversion of `AR-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-068 — The rv64 package has the platform entropy fill of section 5.2 in the same shape as…", path: "tarwin/decisions/ar/ar-068-the-rv64-package-has-the-platform-entropy-fill-1e96a7d6")
enum DecisionAR068TheRv64PackageHasThePlatform1E96A7D6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 package has the platform entropy fill of section 5.2 in the same shape as aarch64 and x64 (`HardwareEntropy.swift`). The Zkr `seed` CSR is a sample source rather than a word source: `rv64FillEntropy(_:from:health:draws:)` packs four ES16 samples into each 64-bit word, the first sample in the low sixteen bits, in at most `draws` CSR polls, successful polls included. BIST and WAIT are transient busy states; DEAD or malformed evidence fails the source permanently. `RvEntropyHealth` is the SP 800-90B repetition-count test with cutoff 2 across assembled words, and every output word is zero unless the fill answers `filled`. `Rv64ProcessorEntropy` is exactly one CSR poll per draw and is constructible only with machine-wide Zkr evidence and evidence that the platform delegated supervisor access to the CSR. Backoff timing, a caller's reaction to `starved`, and loss-of-source policy remain composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 requires a hardware entropy source and sections 7.6 and 13.9 need fresh entropy after boot. Zkr exposes sixteen seed bits a poll with architectural status rather than the one-word primitive shape of aarch64 or x64; fixing one packing order keeps every composition byte-compatible while discarding partial samples on starvation avoids presenting them as a word. The CSR has permanent DEAD and malformed-evidence states unlike RDSEED, so the port can fail those directly; repeated assembled output remains the architectural evidence of a generator stuck while still reporting ES16. A bounded poll count, rather than time, keeps the routine `@AnyContext` and free of a clock. Tests cover packing order, BIST/WAIT starvation and recovery, DEAD and malformed failure, repeats across fills, latched failure, no unnecessary draws and cost independent of history; `tests/EntropyProbe` executes the real CSR boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1312, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
