import DocKit

/// DocKit conversion of `BO-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-089 — On x64 the complete AMX closure of the amx publication modifier is decoded from the…", path: "tarwin/decisions/bo/bo-089-on-x64-the-complete-amx-closure-of-the-e3439abd")
enum DecisionBO089OnX64TheCompleteAmxClosureE3439ABD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On x64 the complete AMX closure of the `amx` publication modifier is decoded from the CPUID snapshot the mandatory admission already captures: leaf 7 subleaf 0 EDX bits 24, 25 and 22 (`amx_tile`, `amx_int8` and `amx_bf16`) together with leaf 0xd subleaf 0 EAX bits 17 and 18, the XSAVE tile-configuration and tile-data state components without which user code cannot use the tiles. Bit 1 of the x64 optional-feature word is this complete closure and nothing less; `writeAdmittedCPUFeatureSet` inserts `amx_bf16`, `amx_int8` and `amx_tile` into the canonical sorted wire set when it is present in `PlatformAdmission.commonOptionalFeatures`. BO-088 grouped AMX with the targets whose evidence needed new leaves, but these three instruction bits and both state bits are already in leaves 7:0 and 0xd:0; only AVX10 and APX still await the larger evidence-contract extension.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5.1 counts a feature only when every core has it, TVISA §30.3 defines the `amx` modifier, and §7.2 makes target admission use the CPU. Refusing `+amx` after BO-088 was therefore a decoder gap rather than missing hardware evidence. As in BO-088 the XSAVE state components are part of the architectural feature available to user code: an instruction subset whose state cannot be saved and restored is not a usable target feature. The kernel still owns runtime enablement and per-process permission for the dynamically sized tile state; tarboot's bit says only that every admitted CPU has the hardware feature closure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1776, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
