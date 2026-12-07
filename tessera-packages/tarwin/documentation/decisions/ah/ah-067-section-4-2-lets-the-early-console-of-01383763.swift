import DocKit

/// DocKit conversion of `AH-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-067 — Section 4.2 lets the early console of a debug image be the firmware framebuffer…", path: "tarwin/decisions/ah/ah-067-section-4-2-lets-the-early-console-of-01383763")
enum DecisionAH067Section42LetsTheEarly01383763 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 4.2 lets the early console of a debug image be the firmware framebuffer, section 6.6 has the boot information block carry its description for that console and the boot splash, and Appendix A.1 gives the fields (`u64` base, `u32` width, height, stride and format) without saying what the stride counts, what the format values are, or what becomes of the framebuffer afterwards; the hosted machine had no display. `HostedFramebuffer` (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareFramebuffer.swift`) is one: 32-bit pixels, the stride counted in pixels and allowed to exceed the width, and the format numbered as the UEFI graphics output protocol numbers its two linear formats (0 red in the low byte, 1 blue), which is what `tarwin-boot`'s `DebugFramebufferMode` already reads from the block. It has no registers: the firmware chose the mode and the kernel cannot change it, so the aperture is mapped like device memory, write-combining (`mapFramebuffer`), and a base of zero in the block means no framebuffer, which is what a headless platform reports. The display belongs to the platform (`HostedResetDomain`), not to a machine: a soft reboot runs no firmware, so what is displayed stays and the next kernel is described the same aperture; a warm or cold reset has the firmware set the mode again, which blanks it. Once a display driver programs the controller (`takeDisplay`) the firmware's mode is over: the aperture is still memory, but nothing of it is shown and the platform describes no framebuffer, so a kernel entered by soft reboot after that draws no early console into memory nobody displays; a reset restores it. The viewer's calls read displayed pixels only, never the row padding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        4.2, 6.6, A.1, 29.3
        """#)

        DocText("Ledger status").docHeading(1).tocID("ledger-status-1")

        DocMarkdown(#"""
        Accepted
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2075, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
