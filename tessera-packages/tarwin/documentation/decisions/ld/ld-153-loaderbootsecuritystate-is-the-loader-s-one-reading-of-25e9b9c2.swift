import DocKit

/// DocKit conversion of `LD-153` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-153 — LoaderBootSecurityState is the loader's one reading of the Appendix A.1 security byte…", path: "tarwin/decisions/ld/ld-153-loaderbootsecuritystate-is-the-loader-s-one-reading-of-25e9b9c2")
enum DecisionLD153LoaderbootsecuritystateIsTheLoaderSOne25E9B9C2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `LoaderBootSecurityState` is the loader's one reading of the Appendix A.1 security byte: bit 0 Secure Boot, bit 1 debug image, bit 2 developer mode, bit 3 standard installation and bit 4 soft reboot. Bits 5 through 7 refuse the state rather than being ignored. The byte is boot-chain evidence written by `tarboot` after boot-set verification; image bytes never choose it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 gives the kernel the security state and section 25.5 makes installation kind and developer mode part of code-signing admission, but the loader otherwise receives booleans whose provenance is only a comment at each call site. One typed decoding keeps the bit meanings beside the trust state that consumes them and fails closed if a newer block revision uses the reserved bits. Tests `BootSecurityStateTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2754, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
