import DocKit

/// DocKit conversion of `PR-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-032 — A native probe entry returns its verdict in one 64-bit word: kind in bits 0 to 7 (0…", path: "tarwin/decisions/pr/pr-032-a-native-probe-entry-returns-its-verdict-in-848adb3d")
enum DecisionPR032ANativeProbeEntryReturnsIts848ADB3D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A native probe entry returns its verdict in one 64-bit word: kind in bits 0 to 7 (0 none, 1 pass, 2 drop, 3 redirect, 4 mark) and the endpoint or mark in bits 8 to 63. An operand on none, pass or drop, or any other kind, is not a verdict.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.3 gives filters a verdict but no machine representation. One register-sized return value needs no memory the probe could write outside its maps and rings, and strict decoding keeps a malformed word from being read as pass.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 365, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
