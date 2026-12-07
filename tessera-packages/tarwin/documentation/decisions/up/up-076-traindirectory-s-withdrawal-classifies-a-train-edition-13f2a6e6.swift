import DocKit

/// DocKit conversion of `UP-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-076 — TrainDirectory's withdrawal classifies a train edition name without following symbolic…", path: "tarwin/decisions/up/up-076-traindirectory-s-withdrawal-classifies-a-train-edition-13f2a6e6")
enum DecisionUP076TraindirectorySWithdrawalClassifiesATrain13F2A6E6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TrainDirectory`'s withdrawal classifies a train edition name without following symbolic links: only a genuine directory of the publication is recursively withdrawn; a file or symbolic link at an edition name is foreign damage and refuses the publication, exactly as UP-075 decided at a manifest name. An entry that vanishes between the directory listing and its inspection is nothing to withdraw, while any other inspection failure is damage evidence rather than absence. Tests: `TrainPublishTests.aFileAtAnEditionNameIsForeignDamageNotAWithdrawal` and `TrainPublishTests.aSymbolicLinkAtAnEditionNameIsForeignDamageNeverAPathOutOfThePublication`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-075 closed the same class at the manifest names but the edition scan still classified through `fileExists`, which follows a symbolic link: a link at `FROM-<root>` whose target was a directory was removed as though it were the edition, and worse, had it survived, a later `begin` would have written signed train objects through the link into foreign namespace. A plain file at an edition name was silently kept although no train object ever stands there. Refusing on any non-directory keeps the publication's every object inside its own root, which is what the whole-object replacement order of UP-073 and UP-075 reasons about.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 45, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
