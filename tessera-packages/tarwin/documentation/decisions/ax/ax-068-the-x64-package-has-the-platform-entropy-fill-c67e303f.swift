import DocKit

/// DocKit conversion of `AX-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-068 — The x64 package has the platform entropy fill of section 5.2 in the same shape as…", path: "tarwin/decisions/ax/ax-068-the-x64-package-has-the-platform-entropy-fill-c67e303f")
enum DecisionAX068TheX64PackageHasThePlatformC67E303F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 package has the platform entropy fill of section 5.2 in the same shape as aarch64 (`HardwareEntropy.swift`). `x64FillEntropy(_:from:health:draws:)` fills an inline array of words in at most `draws` bounded draws, successes included; it answers `filled`, `starved` for transient underflow or `failed`, and zeroes every word on anything but `filled`. `X64EntropyHealth` is the SP 800-90B repetition-count test with cutoff 2 across fills: one repeated 64-bit word fails the source permanently. `X64ProcessorEntropy` is RDSEED exactly once per draw, constructible only with machine-wide x64.v3 evidence; its CF=0 underflow is `busy`. RDRAND remains conditioned DRBG output and is never a substitute seed source. This supersedes AX-037 only about where the bounded retry and health algorithm lives: backoff timing, a caller's reaction to `starved`, and loss-of-source policy remain composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 requires a hardware entropy source and sections 7.6 and 13.9 need fresh entropy after boot. AX-037 fixed the exact one-attempt primitive but left every composition to invent retries and health testing; AA-065 then established that this bounded algorithm belongs with the architecture source so it is checked once. RDSEED has no permanent-failure status, so repeated output is the architectural evidence the port can test; the cutoff of 2 is the repetition-count test for a 64-bit full-entropy sample at a false-positive rate of 2^-64. A bounded draw count, rather than time, keeps the routine `@AnyContext` and free of a clock. Host tests cover order, starvation without poisoning, zeroed partial fills, repeats across fills, latched failure, no unnecessary draws and cost independent of history; the existing `tests/HardwareEntropyProbe` executes the real RDSEED/RDRAND primitive boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1308, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
