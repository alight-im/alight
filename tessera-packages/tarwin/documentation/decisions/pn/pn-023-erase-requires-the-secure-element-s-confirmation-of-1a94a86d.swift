import DocKit

/// DocKit conversion of `PN-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-023 — Erase requires the secure element's confirmation of the user's credential in the same…", path: "tarwin/decisions/pn/pn-023-erase-requires-the-secure-element-s-confirmation-of-1a94a86d")
enum DecisionPN023EraseRequiresTheSecureElementS1A94A86D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Erase requires the secure element's confirmation of the user's credential in the same session; a later failed attempt withdraws it, and each erase consumes it. A device with no credential enrolled may be erased. Erase destroys the keys first, then removes the enrollment, then discards the user data blocks; steps complete only in order and are idempotent. After an erase the slots must be reinstalled, not repaired. Nothing else runs during an erase.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 "after confirming the user's credential". Destroying keys first means an interrupted erase never leaves readable user data. The secure element owns attempt limits (§25), so the kernel only records its verdict.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2787, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
