import DocKit

/// DocKit conversion of `AA-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-065 — The aarch64 package has the platform entropy source of section 5.2 (\"Random\") as one…", path: "tarwin/decisions/aa/aa-065-the-aarch64-package-has-the-platform-entropy-source-76d15204")
enum DecisionAA065TheAarch64PackageHasThePlatform76D15204 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 package has the platform entropy source of section 5.2 ("Random") as one bounded fill over two sources (`HardwareEntropy.swift`). `armFillEntropy(_:from:health:draws:)` fills an inline array of words from an `ArmEntropyWords` source in at most `draws` draws, successes included, so it is `@AnyContext`-safe and its time is bounded; it returns `filled`, `starved` (the source was busy; the caller may try again) or `failed`, and on anything but `filled` every word is zero, so no partial seed leaves it. Each word passes `ArmEntropyHealth`, a repetition-count test with cutoff 2 across fills: a word equal to the one before it fails the source for good. The sources are `ArmProcessorEntropy` (FEAT_RNG, RNDRRS, constructible only when every CPU has it; an instruction failure is `busy`) and `ArmFirmwareEntropy` (the Arm TRNG firmware interface, DEN0098, over SMC: major version 1 and `TRNG_RND64` implemented are required at construction, which draws nothing; each call asks for 192 bits and all three words are used once and erased; `NO_ENTROPY` is `busy`; any other status, or bits set above those asked for, ends the source without another call). `armEntropySourceKind` chooses the processor when every CPU has FEAT_RNG and firmware otherwise. The call is the new assembly routine `tarwin_aarch64_smccc_call`, which returns x0-x3, passes x4-x7 as zero and keeps its result pointer in a callee-saved register.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 requires a hardware entropy source and names FEAT_RNG or a SoC TRNG for aarch64; the spec is silent on how it is drawn. RNDRRS rather than RNDR because the consumer is the seed of a kernel generator and wants reseeded output. Many cores without FEAT_RNG expose their SoC TRNG only through firmware, and DEN0098 is the one interface for that not specific to a SoC. A draw bound rather than a time bound keeps the routine free of a clock. The cutoff of 2 is the SP 800-90B repetition count test for a 64-bit sample of full entropy at a false-positive rate of 2^-64; anything more elaborate belongs to the conditioner that consumes the words (`tarwin-security/random`). A source that broke its contract once is not asked again because a later well-formed answer proves nothing about it. SMCCC 1.0 firmware may overwrite x4-x17, hence the callee-saved pointer; zeroed x4-x7 keep stale kernel values from firmware. Tests: `HardwareEntropyTests` (18, with a benchmark showing a fill costs the same after a million words) and `tests/EntropyProbe` on QEMU, where an EL3 stand-in serves the interface from RNDRRS and can run dry, refuse, repeat itself or be another version.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2631, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
