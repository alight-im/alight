import DocKit

/// DocKit conversion of `IM-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-008 — tarwin-image-stage is a host tool that stands in for the firmware half of tarboot when…", path: "tarwin/decisions/im/im-008-tarwin-image-stage-is-a-host-tool-that-44251b7c")
enum DecisionIM008TarwinImageStageIsAHost44251B7C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-image-stage` is a host tool that stands in for the firmware half of `tarboot` when a kernel image is booted under an emulator: it inspects the image with tarboot's own `inspectUnsignedELF`, chooses the virtual base with `chooseKernelVirtualBase` and the physical placement among suitable memory, installs with `installKernelImage`, encodes a TBIB with `TarwinBoot`, and prefixes entry code that establishes the §6.6 entry state: on x64 a Multiboot header and a 32-bit to long-mode transition over an identity map of the low 4 GiB (CR0 = PE, MP, ET, NE, WP, PG; SSE enabled); on rv64 either a direct jump (supervisor firmware present) or, with `--machine-entry`, an M-mode prologue that delegates traps, opens `menvcfg`/`mstateen0` for shadow stacks and drops to S-mode; on aarch64 a register load and branch. Its entropy is the host's unless `--seed` fixes it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.6 defines the state the kernel is entered in and the composition has to be exercised against exactly that state before `tarboot` runs on firmware. Using tarboot's inspector, placement and installer keeps one implementation of §7.5 and §7.6 loading. `tarwin-arch-x64` has no CR0 write, so CR0 is part of the handoff.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2251, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
