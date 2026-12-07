import DocKit

/// DocKit conversion of `RV-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RV-001 — Handle.replace is a downgrade of the same capability in the same process, not a close plus a create.", path: "tarwin/decisions/rv/rv-001-handle-replace-is-a-downgrade-of-the-same-fcf18bdc")
enum DecisionRV001HandleReplaceIsADowngradeOfFCF18BDC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Handle.replace` is a downgrade of the same capability in the same process, not a close plus a create. Its revocation propagates only to in-flight operations whose recorded admission-time rights dependency intersects the rights the replacement withdrew; operations that required no withdrawn right continue. Close still revokes every operation admitted through that exact process/handle pair, and duplicate handles remain independent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §3.5 says close cancels in-flight operations and says replace atomically substitutes a reduced-rights handle, but does not say whether replacement is close for operations already admitted. Treating it as close would cancel reads that never depended on a withdrawn write right; treating it as no revocation would let an operation continue on authority the caller explicitly surrendered. Recording the operation's required rights at admission is the smallest exact boundary that preserves both the capability rule and useful I/O continuity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3049, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
