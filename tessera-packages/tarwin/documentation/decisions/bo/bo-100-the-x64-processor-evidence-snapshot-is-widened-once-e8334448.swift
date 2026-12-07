import DocKit

/// DocKit conversion of `BO-100` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-100 — The x64 processor-evidence snapshot is widened once from 36 to 44 words to capture…", path: "tarwin/decisions/bo/bo-100-the-x64-processor-evidence-snapshot-is-widened-once-e8334448")
enum DecisionBO100TheX64ProcessorEvidenceSnapshotIsE8334448 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 processor-evidence snapshot is widened once from 36 to 44 words to capture CPUID leaf 7 subleaf 1 and leaf 0x24 subleaf 0; IA32_VMX_PINBASED_CTLS and IA32_VMX_PROCBASED_CTLS2 move to words 40–41 and words 42–43 remain zero. Bit 2 of the x64 optional-feature word is the complete AVX10.2 publication closure: leaf 7:1 EDX bit 19 and leaf 0x24:0 EBX version at least 2, the x64.v4 closure, the AVX-512 IFMA/VBMI/VBMI2/VNNI/BITALG/VPOPCNTDQ/FP16 subsets and BF16, and the wide-vector XSAVE state. Bit 3 is the complete APX closure: leaf 7:1 EDX bit 21 with XSAVE leaf 0xd:0 EAX bit 19. `writeAdmittedCPUFeatureSet` inserts `apx_f`, `avx10_1`, `avx10_2` and the eight extended AVX-512 names into the canonical sorted wire set, so `x64.avx10_2` is admitted only with both independent closures and `x64.apx` only with APX beside them. This supersedes only BO-088's statement that AVX10 and APX remain undecoded.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §5.1 counts acceleration when every core has it, and TVISA already names `x64.avx10_2` and `x64.apx`; refusing them everywhere was a snapshot-contract gap, not absent evidence. Rows are interpreted only when the CPU-reported maximum leaf and leaf-7 subleaf cover them, so snapshot rows can never manufacture features on older processors. The XSAVE component bits are part of the hardware closure user code can use, as in BO-088 and BO-089; the kernel still owns runtime enablement. A single extension captures both related leaves rather than giving every x64 probing path a second evidence format. Tests: `X64ProcessorAdmissionTests` covers complete-only evidence and unsupported rows; `BaselineFeatureSetTests` covers exact target admission through the canonical wire set.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3059, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
