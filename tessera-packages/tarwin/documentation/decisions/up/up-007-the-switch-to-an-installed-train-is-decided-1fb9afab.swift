import DocKit

/// DocKit conversion of `UP-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-007 — The switch to an installed train is decided once: full reboot when firmware or tarboot…", path: "tarwin/decisions/up/up-007-the-switch-to-an-installed-train-is-decided-1fb9afab")
enum DecisionUP007TheSwitchToAnInstalledTrain1FB9AFAB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The switch to an installed train is decided once: full reboot when firmware or `tarboot` changes; live activation only when the train records no kernel or system-call-table change, the running train is the manifest's previous train and the running kernel and table digests equal the manifest's; otherwise soft reboot when the platform supports it and the new train's 52-train window contains the running train; otherwise full reboot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2's record compares with the previous train only, so a system two trains behind cannot rely on it; §33.4 lets the new kernel reject a boot information block from a train outside its window, so such a soft reboot must not be attempted.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2093, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
