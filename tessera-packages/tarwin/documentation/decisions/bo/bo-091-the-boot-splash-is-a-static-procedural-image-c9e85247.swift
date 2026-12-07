import DocKit

/// DocKit conversion of `BO-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-091 — The boot splash is a static procedural image drawn by tarboot into the linear…", path: "tarwin/decisions/bo/bo-091-the-boot-splash-is-a-static-procedural-image-c9e85247")
enum DecisionBO091TheBootSplashIsAStaticC9E85247 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The boot splash is a static procedural image drawn by tarboot into the linear framebuffer as soon as that framebuffer is accepted, before boot-set verification and measurement. It clears only the visible width of every row to a dark background and centres a two-by-two mosaic of four tesserae whose tile size is one eighth of the smaller display dimension, separated by a narrow background joint; stride padding is never written. A display smaller than 32 pixels in either dimension, a misaligned aperture or a short buffer receives no write, because absence of decoration is not a boot failure. No bitmap asset, text or progress indication is used.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 6.6 says the framebuffer is described for the early console on debug images and the boot splash but does not define the splash. A procedural image needs no unauthenticated asset in the boot flow and allocation-free bounded stores suit tarboot's kernel-profile constraints. The mosaic is the product-neutral Tessera mark; keeping it static avoids inventing progress before the kernel runs, and drawing it before authentication keeps it independent of boot-set contents.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2845, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
