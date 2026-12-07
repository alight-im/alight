import DocKit

/// DocKit conversion of `AX-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-064 — x64 optional machine-feature evidence is one architecture value…", path: "tarwin/decisions/ax/ax-064-x64-optional-machine-feature-evidence-is-one-architecture-371b4052")
enum DecisionAX064X64OptionalMachineFeatureEvidenceIs371B4052 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 optional machine-feature evidence is one architecture value, `X64OptionalMachineFeatureEvidence` (`tarwin-arch-x64/Sources/TarwinArchX64/OptionalMachineFeatures.swift`), decoded from CPUID leafs 7.0, 7.1, D.0, D.1 and 24.0 rather than inferred from image-target names. AVX10 is usable only when CPUID.7.1:EDX[19] is present together with a nonzero leaf-24 version and at least one architected vector length; a malformed leaf-24 row is no usable evidence. AVX10 shares the AVX-512 ZMM/opmask state image, so `X64AVX512MachineEvidence` now treats coherent AVX10 evidence as requiring the same eager state even when AVX-512F itself is absent. The machine-wide form is `intersected(with:)`: independent instruction subsets, XSAVE controls, LASS and FRED survive only on both CPUs, vector lengths intersect, and versioned AVX10 survives at the lower common version. The kernel-side `x64ReadOptionalMachineFeatureEvidence` reads the executing CPU directly where the fixed stage-0 snapshot has no rows for leaf 7.1, leaf D.1 or leaf 24. Evidence never enables a control by itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 says AVX-512, AVX10, AMX, APX, LASS and FRED are used when present, but does not say how their scattered CPUID evidence composes or how versioned AVX10 evidence intersects on heterogeneous cores. Guessing a version or vector length would admit instructions the machine did not enumerate, while treating any malformed row as presence would make XCR0 and context layout depend on untrusted width guesses. The lower-version intersection is the only version both CPUs can execute; the width intersection is exact because vector lengths are independent architectural evidence. Direct CPUID reading keeps machine evidence paired with the CPU being admitted instead of waiting for a boot-loader snapshot extension, and host tests cover coherent and malformed AVX10 rows, AVX10-only ZMM state admission, decomposition of every leaf and the machine-wide intersection.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2729, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
