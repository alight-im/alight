import DocKit

/// DocKit conversion of `QE-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-017 — For x64 secure-uefi, the harness extends only its executable copy of tarboot's QEMU…", path: "tarwin/decisions/qe/qe-017-for-x64-secure-uefi-the-harness-extends-only-a6987517")
enum DecisionQE017ForX64SecureUefiTheHarnessA6987517 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        For x64 `secure-uefi`, the harness extends only its executable copy of tarboot's QEMU platform stand-in build script and UEFI runner admission gate to x64, both by exact text replacement. The stand-in source and compile line remain tarboot's; if either owner script changes, the harness stops rather than patching an unknown integration. When tarboot appears on that chain without the stand-in's console report, evaluation fails as a harness inconsistency. The stock-firmware `tarboot-uefi` control still starts tarboot directly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarboot offers the stand-in for aarch64 because every x64 processor QEMU emulates lacks section 5.1 hardware, but the end-to-end harness can run QEMU on the host x64 processor through KVM (QE-014/QE-016). The stand-in itself is architecture-independent except for its image format, so building the same source through the owner compile line validates the real Secure Boot firmware-version admission chain without editing tarboot; the unsigned-firmware control remains direct so the two boot paths stay distinguishable. The console-report check closes the otherwise identical refusal evidence that would let a direct boot masquerade as the stand-in chain, and failing closed keeps the harness honest when tarboot's integration changes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2322, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
