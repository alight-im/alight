import DocKit

/// DocKit conversion of `SE-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-057 — The rights of resources (section 25.2, \"handle rights of resources\") are held in…", path: "tarwin/decisions/se/se-057-the-rights-of-resources-section-25-2-handle-ea61386f")
enum DecisionSE057TheRightsOfResourcesSection25EA61386F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rights of resources (section 25.2, "handle rights of resources") are held in `ProtectedResourceDirectory` (`tarwin-security/Sources/TarwinSecurity/ProtectedRecordTables.swift`) over the SE-049 directory layout. The slot of a resource is its kind, the directory has a slot for every kind and lies in one protected page (refused otherwise), so one alias covers every store and the gate's one-per-kind search. The kernel calls `create` for each resource object while it boots and `seal` before user code runs; afterwards `narrow` removes rights and `destroy` clears the record of a destroyed object, and nothing else is accepted. A resource handle's rights word, which lives in an ordinary handle table, is never authority by itself: a privileged operation asks `permits(kind:object:handleRights:required:)`, which holds only when the handle carries the required rights and the protected record grants everything the handle carries to exactly that object under that kind. Words that do not decode grant nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §25.2 names handle rights of resources as protected data but handle tables are ordinary per-process kernel memory that every handle operation writes; putting them behind the gate would put the gate on the IPC fast path. Resources are ten objects made at boot (§9.4), so the protected fact is small: which object is the resource of each kind and the most its handles may carry. Checking each use against it makes a forged or widened resource handle worthless without gating handle-table writes. One page keeps the store to one alias; slot = kind makes the check one record read (benchmark `testResourceAuthorityChecksAtScale`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2394, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
