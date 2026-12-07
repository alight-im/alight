import DocKit

/// DocKit conversion of `BO-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-087 — The trusted CPU-feature set tarboot uses for target admission is encoded from…", path: "tarwin/decisions/bo/bo-087-the-trusted-cpu-feature-set-tarboot-uses-for-ca67832b")
enum DecisionBO087TheTrustedCpuFeatureSetTarbootCA67832B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The trusted CPU-feature set tarboot uses for target admission is encoded from `PlatformAdmission.commonOptionalFeatures`, not a fixed baseline list. On aarch64 the per-CPU evidence snapshot also decodes the TVISA user features of the publication targets from ID_AA64ISAR0/1: RNG, AES, PMULL, SHA1, SHA2, SHA3, SHA512, FHM, BF16 and I8MM are bits 16...25 of tarboot's optional-feature word, above the kernel architecture package's machine-control bits; MTE, FPAC, GCS, SVE2 and SME2 keep their architecture-package positions. On rv64 the existing complete rv64.zvk closure bit and the Zkr bit are encoded. `writeAdmittedCPUFeatureSet` writes the canonical sorted wire feature set, with the baseline included because the admission token exists only after every core passed mandatory evidence; bits without a TVISA feature-name mapping are conservatively omitted. x64 still writes only x64.v3 because BO-039's mandatory snapshot establishes no optional acceleration. The UEFI applications and raw payload size and fill the evidence buffer through this one primitive.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5.1 counts a feature only when every core has it and §7.2 makes target-feature admission use the CPU, while TVISA §30.3 publishes nonbaseline targets and modifiers. Keeping only the baseline in trusted evidence made tarboot refuse `aarch64.v86`, `aarch64.v9`, modifier targets and `rv64.zvk` even on machines whose complete processor intersection supported them; inventing them without per-core evidence would have been worse. The intersection was already proof-carrying, so the narrow boundary is the encoding from it. x64 remains conservative rather than inferring optional features from a snapshot that does not establish their complete architectural contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1774, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
