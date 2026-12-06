import DocKit

/// DocKit conversion of `TJ-008` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "TJ-008 — A TRFS journal mutation epoch is the mount token paired with the current anchor…", path: "tarwin/decisions/tj/tj-008-a-trfs-journal-mutation-epoch-is-the-mount-81d54c99")
enum DecisionTJ008ATrfsJournalMutationEpochIs81D54C99 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A TRFS journal mutation epoch is the mount token paired with the current anchor generation, without the head digest
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The specification requires mutable mappings to bind to mount incarnation and anchor generation "not merely a digest" but does not define the representation. Generation numbers never wrap and are unique within one mount's serialized writer, so mount+generation distinguishes a fork that republishes the same digest and a remount after an uncertain flush. Adding the digest would not strengthen that distinction and would invite exactly the digest-only comparison the specification forbids
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 15, in the Tessera implementation decision log.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
