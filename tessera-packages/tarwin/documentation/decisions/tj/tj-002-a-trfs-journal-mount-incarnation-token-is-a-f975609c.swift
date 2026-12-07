import DocKit

/// DocKit conversion of `TJ-002` from the Tessera implementation decision log.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TJ-002 — A TRFS journal mount-incarnation token is a caller-supplied UInt64 that the volume…", path: "tarwin/decisions/tj/tj-002-a-trfs-journal-mount-incarnation-token-is-a-f975609c")
enum DecisionTJ002ATrfsJournalMountIncarnationTokenF975609C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A TRFS journal mount-incarnation token is a caller-supplied `UInt64` that the volume mounter must never reuse for a later mount of the same volume
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The reserved-extent rules require binding access to one writable mount incarnation but do not define an incarnation representation or entropy source. The kernel mount owner already serializes mount state and can generate or retain incarnation identities in whatever namespace it owns; the journal compares exact tokens and must not invent randomness or a machine-global registry inside an allocation-free storage codec
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `docs/decisions.md`, line 9, in the Tessera implementation decision log.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
