import DocKit

/// DocKit conversion of `PN-072` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-072 — The hosted panic composition uses the hosted platform's real persistent error store…", path: "tarwin/decisions/pn/pn-072-the-hosted-panic-composition-uses-the-hosted-platform-2b44f66c")
enum DecisionPN072TheHostedPanicCompositionUsesThe2B44F66C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted panic composition uses the hosted platform's real persistent error store through `TarwinArchHostedTrace`'s `HostedPanicStores`, never a second test firmware model. Every `HostedKernel` boot constructs the kernel-ports composition, whose firmware store is present when the reset domain publishes a usable one; the panic mirror is the same ERST interpreter, device-register mapping, timing and non-volatile store a hosted production kernel uses. Collection in the tests is likewise performed by a newly booted machine on the same reset domain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The earlier hosted panic fixture implemented its own ERST-like table and registers, so even a correct panic mirror proved only the trace package's interpreter against a parallel model rather than the platform the hosted kernel actually has. Removing the duplicate model makes the section 30 hosted evidence cover the real firmware store boundary end to end: panic mirror, loss of the reserved RAM, next-boot collection, foreign records, full stores and hung firmware.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 148, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
