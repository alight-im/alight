import DocKit

/// DocKit conversion of `BO-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-088 — On x64 the complete AVX-512 closure of the x64.v4 publication target is decoded from…", path: "tarwin/decisions/bo/bo-088-on-x64-the-complete-avx-512-closure-of-7bb3288b")
enum DecisionBO088OnX64TheCompleteAvx5127BB3288B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On x64 the complete AVX-512 closure of the `x64.v4` publication target is decoded from the CPUID snapshot the mandatory admission already captures: leaf 7 subleaf 0 EBX bits 16, 17, 28, 30 and 31 (avx512f, dq, cd, bw, vl) together with leaf 0xd subleaf 0 EAX bits 5, 6 and 7, the XSAVE opmask, ZMM_Hi256 and Hi16_ZMM state components without which user code cannot use the wide vectors. Bit 0 of the x64 optional-feature word is this complete closure and nothing less; `writeAdmittedCPUFeatureSet` inserts `avx512bw`, `avx512cd`, `avx512dq`, `avx512f` and `avx512vl` into the canonical sorted wire set when it is present in `PlatformAdmission.commonOptionalFeatures`, and the x64 UEFI application sizes and fills its evidence buffer through the admitted primitive like the other architectures. AVX10, APX, AMX and LA57 are not decoded: their evidence lives in CPUID leaves the fixed 36-word snapshot does not capture (7:1, 0x24), so `x64.avx10_2`, `x64.apx` and `+amx` targets remain refused everywhere rather than admitted without per-core proof.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5.1 counts a feature only when every core has it, TVISA §30.2 publishes `x64.v4` and §30.3 builds it, and §7.2 makes target admission use the CPU. BO-087 left x64 writing only the baseline because BO-021's snapshot was described as carrying no optional acceleration, but the v4 subsets all live in leaf 7:0 EBX, which the snapshot already captures for the baseline's own bits, so the refusal was of the decoder's making, not the evidence's. The XSAVE state components are required because an instruction subset the kernel cannot save and restore is not a feature user code has; they are CPU capabilities reported beside the instructions, not an OS enablement choice. Extending the snapshot to the AVX10 and AMX leaves is a larger change to the evidence contract every x64 probing path must capture, so it is its own decision when those targets are needed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1775, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
