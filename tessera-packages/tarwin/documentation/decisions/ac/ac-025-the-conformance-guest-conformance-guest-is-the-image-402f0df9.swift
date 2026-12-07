import DocKit

/// DocKit conversion of `AC-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-025 — The conformance guest (conformance/guest) is the image the QEMU-suite executor boots…", path: "tarwin/decisions/ac/ac-025-the-conformance-guest-conformance-guest-is-the-image-402f0df9")
enum DecisionAC025TheConformanceGuestConformanceGuestIs402F0DF9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest (`conformance/guest`) is the image the QEMU-suite executor boots: Embedded Swift for aarch64, x64 and rv64, linked with the kernel packages themselves and running each planned case against them. Its reset, trap and secondary-processor entry stubs are assembly under `conformance/guest/boot`, one file per instruction set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §34 needs suites that run on all three instruction sets before the kernel can boot itself. §1.4 confines kernel assembly to `tarwin-arch-*`; this is test scaffolding outside the kernel image, and it needs only entry, trap and processor-start stubs, so it does not borrow the kernel's entry paths (which it would otherwise have to trust while testing them).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2229, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
