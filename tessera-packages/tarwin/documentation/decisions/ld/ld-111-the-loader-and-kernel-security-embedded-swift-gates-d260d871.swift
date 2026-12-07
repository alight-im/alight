import DocKit

/// DocKit conversion of `LD-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-111 — The loader and kernel-security Embedded Swift gates compile every Swift file in their…", path: "tarwin/decisions/ld/ld-111-the-loader-and-kernel-security-embedded-swift-gates-d260d871")
enum DecisionLD111TheLoaderAndKernelSecurityEmbeddedD260D871 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The loader and kernel-security Embedded Swift gates compile every Swift file in their kernel module directories through shell source globs rather than hand-maintained filename lists. The loader gate first compiles only the fixed-value TarwinSecurity module surface it imports; the security gate compiles the complete kernel-resident module and excludes only the separate security-service target.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§7, 8.2 and 25 require the kernel loader and security decisions to run in the no-implicit-allocation kernel profile but do not define host-side proof composition. A filename list can silently omit newly added kernel files, as it did for loader-record cursors, early images, kernel installation and key/cryptography boundaries; globbing the module directory makes coverage follow module membership rather than memory. Splitting at the target boundary preserves SE-033's kernel/service separation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1556, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
