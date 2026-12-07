import DocKit

/// DocKit conversion of `BO-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-095 — Train 26.11.1 assigns TBIB command-option bits 0 through 4 as suppress boot splash…", path: "tarwin/decisions/bo/bo-095-train-26-11-1-assigns-tbib-command-option-adb7b0a4")
enum DecisionBO095Train26111AssignsTbibADB7B0A4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Train 26.11.1 assigns TBIB command-option bits 0 through 4 as suppress boot splash, suppress early console, keep early console, verbose bootstrap log and extended startup checks. Keeping the console and verbose bootstrap detail are valid only with the debug-image security bit; suppressing output and extended self-checks are valid on every image. Every higher bit is invalid in the handoff rather than ignored, and a signature allowance is admissible only inside the train's assigned mask. `tarwin-image/bootopts` is the kernel-side definition and decodes the filtered word of the kernel's own train; there is no cross-train translation. This assignment supersedes the zero-option placeholder policy recorded while no kernel option had a meaning (BO-077). Because the image tools already sit above tarboot, tarboot cannot import this package without a package cycle; its signing-policy filter must mirror exactly these assigned bits for a filtered handoff to be admissible, as the two sides already do for the §7.6 position set.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.1 says the bits are defined per train and section 6.3 says only options the signature allows may reach the block, but neither gives the train's assignment. Fail-closed unassigned bits detect corruption of the filtered path, while debug-only output options must not become a release-image disclosure because a handoff bit was set outside the signed security state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2999, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
