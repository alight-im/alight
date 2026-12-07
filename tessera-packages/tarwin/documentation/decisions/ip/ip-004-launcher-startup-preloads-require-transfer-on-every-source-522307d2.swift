import DocKit

/// DocKit conversion of `IP-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-004 — Launcher startup preloads require Transfer on every source handle even though the…", path: "tarwin/decisions/ip/ip-004-launcher-startup-preloads-require-transfer-on-every-source-522307d2")
enum DecisionIP004LauncherStartupPreloadsRequireTransferOn522307D2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Launcher startup preloads require Transfer on every source handle even though the privileged write does not require Transfer on the child's bootstrap channel. The batch is preflighted after reserving and before moving anything; failure withdraws the reserved child bootstrap name, leaving no visible handle in either table.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.2 says the kernel installs the startup handles the Launcher lists but does not define the authority needed for those source handles. Transfer is the generic right for moving a handle through a channel. The kernel-mediated destination does not make the source capability irrelevant, and whole-batch preflight avoids partially moving a startup list.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 680, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
