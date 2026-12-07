import DocKit

/// DocKit conversion of `AA-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-078 — The aarch64 kernel MMIO boundary validates only width, natural alignment and membership…", path: "tarwin/decisions/aa/aa-078-the-aarch64-kernel-mmio-boundary-validates-only-width-772e250f")
enum DecisionAA078TheAarch64KernelMmioBoundaryValidates772E250F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 kernel MMIO boundary validates only width, natural alignment and membership in Tarwin's kernel range for the selected descriptor format, then performs exactly one scalar access through the assembly primitives. The 48-bit kernel-range base is `0xffff_8000_0000_0000` (Tarwin's upper-2^47 policy range, not every address TTBR1 can translate) and the FEAT_LPA2 base is `0xfff0_0000_0000_0000` (the upper 2^52). Device memory attributes, access ordering beyond the primitive's bracketing barriers, decode and completion readback remain composition responsibilities.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 19.3 requires device-memory mappings but does not define the architecture's scalar MMIO surface. x64 and rv64 already expose validated exact-width primitives; aarch64 had the assembly routines but no safe Swift boundary, leaving GIC special cases as the only users. Making validation reject the 48-bit policy hole and the LPA2 extension when the wrong format is selected prevents a wrong-regime kernel virtual address from becoming a device access while keeping the primitive fixed-cost and allocation-free. Host tests cover the range boundary, natural alignment, invalid widths, the 48-bit policy hole and the LPA2 format split.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2876, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
