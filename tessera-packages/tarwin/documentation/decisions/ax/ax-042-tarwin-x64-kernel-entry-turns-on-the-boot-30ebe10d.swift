import DocKit

/// DocKit conversion of `AX-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-042 — tarwin_x64_kernel_entry turns on the boot CPU's security controls before it calls the…", path: "tarwin/decisions/ax/ax-042-tarwin-x64-kernel-entry-turns-on-the-boot-30ebe10d")
enum DecisionAX042TarwinX64KernelEntryTurnsOn30EBE10D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin_x64_kernel_entry` turns on the boot CPU's security controls before it calls the bootstrap: CR0.WP, then CR4.SMEP, SMAP and UMIP and CR4.CET, each exactly where CPUID leaf 7 enumerates it, `clac` once SMAP is on, and IA32_S_CET with indirect-branch tracking where enumerated. A control the CPU does not enumerate is not written; the bootstrap's feature admission (`X64ProcessorFeatures`) is what refuses a CPU without a mandatory one. The boot CPU's supervisor shadow stack is activated by the bootstrap through `tarwin_x64_activate_shadow_stack` (`x64ActivateSupervisorShadowStack`) once the kernel's own tables map a shadow-stack page; that primitive writes and consumes a restore token, pushes one word with a local call and rewrites it to its own return address, so it returns normally. Both it and the secondary trampoline set SH_STK_EN together with WR_SHSTK_EN before the first WRSS.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires each CPU to enable its security features before any other kernel code, and section 6.6 gives the boot CPU only the loader's identity map, which holds no shadow-stack page. Writing an unenumerated CR4 bit or the CET MSR would fault before any diagnostic exists, so absence is left to the admission that can report it, as on aarch64. WRSS needs the shadow stack enabled as well as write-enabled, so write enable alone is not enough to build the token. `tests/KernelEntryProbe` executes the entry under QEMU and checks CR0, CR4, RFLAGS.AC and IA32_S_CET against CPUID; UMIP and CET cannot execute on the available emulator or host, so those paths are assembled and statically checked only.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1733, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
