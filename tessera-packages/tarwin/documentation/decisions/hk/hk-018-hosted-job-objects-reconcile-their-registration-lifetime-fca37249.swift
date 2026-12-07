import DocKit

/// DocKit conversion of `HK-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-018 — Hosted job objects reconcile their registration lifetime at serialized kernel boundaries.", path: "tarwin/decisions/hk/hk-018-hosted-job-objects-reconcile-their-registration-lifetime-fca37249")
enum DecisionHK018HostedJobObjectsReconcileTheirRegistrationFCA37249 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted job objects reconcile their registration lifetime at serialized kernel boundaries. A registered job holds one kernel reference; when neither a live process handle table nor queued IPC reaches it, the kernel performs the one-way last-handle-close transition exactly once, applies kill-on-close to current members, removes the registration once the job has no member processes or child jobs, and releases the kernel reference. The root job is never removed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §9.1 destroys objects when their last reference ends and §11.4 makes kill-on-close depend on the last job handle, but those rules cannot be observed by refcount alone while the job-tree registration itself is a kernel reference. Boundary reconciliation is the narrowest honest implementation in the serialized hosted kernel: user reachability is exact at each syscall boundary, close remains one-way even if a transferred handle arrives later, and the registration reference is released only after the tree no longer needs the node.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1001, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
