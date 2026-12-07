import DocKit

/// DocKit conversion of `BO-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-082 — The framebuffer description of the boot information block (Appendix A.1 offset 56…", path: "tarwin/decisions/bo/bo-082-the-framebuffer-description-of-the-boot-information-block-11493f8e")
enum DecisionBO082TheFramebufferDescriptionOfTheBoot11493F8E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The framebuffer description of the boot information block (Appendix A.1 offset 56, TW-051) is filled on both boot paths and only for a linear aperture of 32-bit pixels: stride in pixels, format 0 (red in the low byte) or 1 (blue in the low byte), base 0 and all fields zero for none. On UEFI `tarboot` takes the current graphics output mode: `PixelRedGreenBlueReserved8BitPerColor` is 0, `PixelBlueGreenRedReserved8BitPerColor` is 1, and `PixelBitMask` is handed over as 0 or 1 when its red, green and blue masks are exactly those of that layout (`graphicsOutputPixelFormat`); any other mask and `PixelBltOnly` describe no framebuffer. On the raw payload the boot chain declares the display it left configured as a `simple-framebuffer` node of the device tree: the first node in tree order that is a child of the root or of `/chosen` (which must then carry an empty `ranges`), is not disabled, and has `reg` in its parent's cells (one or two each), `width`, `height`, `stride` in bytes (a multiple of 4, at least four times the width) and a `format` of `a8r8g8b8` or `x8r8g8b8` (format 1) or `a8b8g8r8` or `x8b8g8r8` (format 0), with an aperture that is 4-byte aligned, not at address zero and holds `stride` times `height` bytes (`socFramebuffer`). The payload describes it only when the memory map it writes keeps the whole aperture out of usable memory, that is when every byte of it inside a memory bank is inside a reservation of the tree (`socFramebufferIsKeptFromMemory`). A declaration that fails any of this is not a refusal to boot: the kernel is told of no framebuffer. `tarwin-boot` reads the fields back with `describedFramebuffer`, which accepts exactly what is written here
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 has the block carry "the framebuffer description (for the early console on debug images and the boot splash)" and A.1 named five fields without their meaning; the raw payload left them zero, so a SoC machine had neither console nor splash however its chain had set the panel up, and a UEFI machine whose firmware reports its 32-bit mode as a bit mask (common on SoC UEFI ports) had none either. `simple-framebuffer` is the binding boot chains already use to hand a configured display on (U-Boot, the Asahi and Qualcomm chains), in both of the places listed. The 16-bit and 10-bit-per-channel formats of that binding and other bit masks are not described rather than converted or given new format numbers: the block is read by every kernel of the train window, and a kernel must never meet a format it cannot draw. Describing a framebuffer that lies in usable memory would have the kernel's allocator hand out the pixels, or the console draw over allocated pages, so the map decides; a display is never worth stopping a boot for, so every failure here is silence, unlike the panic record region of BO-081. Evidence: host tests `soCFramebufferIsTheFirstUsableOneTheChainDeclares`, `soCFramebufferIsDescribedOnlyWhenTheMapKeepsItFromUsableMemory`, `graphicsOutputModesAreHandedOverOnlyAsOneOfTheTwoLinearLayouts` (`tarboot`), `aBlockDescribesAFramebufferOnlyWithALinearMode` (`tarwin-boot`); on QEMU `virt` `tarboot/soc/qemu/boot.sh` has the chain declare a 640 by 480 framebuffer in reserved memory and the test kernel require the described mode, find it outside the map's usable memory and draw to its last pixel, then boots a chain that declares it in usable memory and requires that none is described; `tarboot/uefi/qemu/boot.sh` on aarch64 has firmware drive a `ramfb` display and the test kernel require the same of the graphics output mode it is told of
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1769, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
