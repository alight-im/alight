import DocKit

/// DocKit conversion of `PR-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-028 — A Probe attachment is bound at the public attach boundary to an exact kind-26 kernel…", path: "tarwin/decisions/pr/pr-028-a-probe-attachment-is-bound-at-the-public-bc46c6c8")
enum DecisionPR028AProbeAttachmentIsBoundAtBC46C6C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Probe attachment is bound at the public attach boundary to an exact kind-26 kernel object before image parsing or verification work; that object must still have zero closeable handle references, so no close can race the not-yet-bound attachment. Its maximum rights are only Duplicate, Transfer and Inspect; close is not a rights-checked operation and no other object operation exists for the type. The attachment records the object koid, and the handle table's exact closed last-handle report for that kind and koid performs the same unpublish-drain-unpin detach as an explicit detach. Destruction without a last-handle report, a wrong kind/koid or an ordinary non-last close does not detach.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.2 makes an attached probe a kernel object and section 27 makes Probe.attach return a handle whose last close detaches, but neither defines its rights, initial handle state or how the object lifecycle reaches hook state. Duplicate and transfer are meaningful because the capability may deliberately move or share lifetime ownership, while Inspect is the generic metadata operation; broader object rights would have no probe operation to authorize. Binding koid identity prevents an unrelated Probe close or object destruction after extended kernel references from becoming detach authority, while using last-handle rather than destruction matches the object layer's capability-lifetime semantics.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 359, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
