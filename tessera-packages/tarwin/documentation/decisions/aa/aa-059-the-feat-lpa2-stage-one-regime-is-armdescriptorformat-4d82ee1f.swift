import DocKit

/// DocKit conversion of `AA-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-059 — The FEAT_LPA2 stage-one regime is ArmDescriptorFormat.bits52, a parameter (default…", path: "tarwin/decisions/aa/aa-059-the-feat-lpa2-stage-one-regime-is-armdescriptorformat-4d82ee1f")
enum DecisionAA059TheFeatLpa2StageOneRegime4D82EE1F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The FEAT_LPA2 stage-one regime is `ArmDescriptorFormat.bits52`, a parameter (default `.bits48`) of everything that states a descriptor, a root register or an invalidation operand in `tarwin-arch-aarch64`. `ArmEL2TranslationConfiguration(format: .bits52)` is admitted only with `.lpa2Stage1` machine-wide and programs TCR_EL2.DS, the machine's own output size up to 52 bits (IPS 6) and T1SZ 12; T0SZ stays 16. The kernel half is then the upper 2^52 with a root of 32 entries (`armWalkIndex(_:level:inputBits:)`, `kernelInputBits`), and the user half stays 2^48 with the 2^47 bound of section 13.1. Descriptors hold output address bits [49:14] in place and bits [51:50] in bits [9:8]; leaves have no shareability field and take inner shareable from TCR_EL2.SH0 and SH1. `armKernelBlock64GiB`, `armKernelDirectMapBlock64GiB` and `ArmKernelTranslation.insertDirectMap64GiB` make the 64 GiB level-one block, which `armStageOneDescriptorKind` classifies as a leaf only in this format; 32 MiB blocks and pages are available beside it. A TTBR value carries root bits [51:48] in register bits [5:2]. A range invalidation operand's base is address bits [52:16], so `armTlbiRangeOperand` refuses a start off a 64 KiB boundary and `ArmTlbiInvalidationPlan` issues up to three single-page instructions to reach one. The three table builders take the format, the finished roots carry it, and `armEnableTranslation` refuses roots whose format differs from the configuration's. The enable and retire routines take the lowest kernel-half address from T1SZ instead of a constant. Limits: the builders and the root-switch routines keep translation tables themselves below 2^48, and the format is chosen once at boot for the whole machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.1 and 13.2 give aarch64 a 2^52 kernel half and 64 GiB direct-map blocks where FEAT_LPA2 is in use, and section 5.1 lists the feature as optional; AA-043 left the regime unprogrammed. TCR_ELx.DS changes the meaning of descriptor bits [9:8] for every table of both halves, so the format is one property of the regime threaded through each encoder, not a per-leaf flag: a 48-bit-format leaf under DS reaches another frame. The user half keeps T0SZ 16 because section 13.1 fixes it at four levels and 2^47 either way. Tables below 2^48 keep a table link the same word in both formats and leave the assembly's root checks unchanged; boot and early allocators hand out low memory, and a machine whose only RAM is above 2^48 is not a section 5 target. The 64 GiB insert refuses a block containing the root's own tables, as the 32 MiB one does, so such a block is mapped with 32 MiB blocks around them (MM-193 accepts the two sizes side by side). `tests/LPA2TranslationProbe/run.sh` runs the regime on QEMU's walker (QEMU 7.0 or later): a kernel address below 0xffff_0000_0000_0000, the level-one block, a 48-bit-format leaf not reaching its frame, and range invalidation from an unaligned start. Output bits [51:48] and roots above 2^48 are covered by host tests only, because the QEMU virt machine has no RAM there.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2625, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
