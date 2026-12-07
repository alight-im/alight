import DocKit

/// DocKit conversion of `IM-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-003 — The linker emits the unsigned intermediate only: notes 1 (BLAKE3 over the final file…", path: "tarwin/decisions/im/im-003-the-linker-emits-the-unsigned-intermediate-only-notes-51ffe446")
enum DecisionIM003TheLinkerEmitsTheUnsignedIntermediate51FFE446 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The linker emits the unsigned intermediate only: notes 1 (BLAKE3 over the final file with its descriptor zeroed), 3 (`[]`), 4, 5 and 7 (profile kernel, kind kernel), all in non-loaded file bytes after the last loaded page. Note 5 for a baseline build is decoded from `TarwinLoader`'s canonical baseline feature set. `linkKernelImage` fails unless `TarwinLoader.inspectUnsignedArtifact` accepts its own output.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE separates linking from signing; note 2 belongs to the signer. Deriving the feature set from the consumer's definition keeps producer and consumer from drifting, and self-inspection means no artifact the loader would refuse leaves the tool.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2003, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
