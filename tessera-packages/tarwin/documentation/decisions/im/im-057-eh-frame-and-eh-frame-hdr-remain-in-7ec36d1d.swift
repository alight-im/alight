import DocKit

/// DocKit conversion of `IM-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-057 — .eh_frame and .eh_frame_hdr remain in the image inventory of executables, frameworks…", path: "tarwin/decisions/im/im-057-eh-frame-and-eh-frame-hdr-remain-in-7ec36d1d")
enum DecisionIM057EhFrameAndEhFrameHdr7EC36D1D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `.eh_frame` and `.eh_frame_hdr` remain in the image inventory of executables, frameworks and drivers but are foreign sections in an image of role `kernel`; `tarwin-image-link` refuses them before layout.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 8.1 rule 4 states that the kernel is built without unwind tables, while section 7.1's inventory includes unwind tables for images generally. The composition's `kernel.ld` already discarded them, but the image tool's acceptance is the contract other inputs rely on: silently discarding or carrying them would either hide a bad kernel link or put a forbidden mechanism in the image. Refusal makes the kernel-specific exception exact while leaving the other boot-set roles' unwinding intact. Test: `KernelImageLinkTests.kernelImagesCarryNoUnwindTables`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2978, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
