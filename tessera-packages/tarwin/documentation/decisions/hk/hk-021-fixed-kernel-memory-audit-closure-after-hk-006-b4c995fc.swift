import DocKit

/// DocKit conversion of `HK-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-021 — Fixed kernel-memory audit closure: after HK-006 through HK-020 every fixed table whose…", path: "tarwin/decisions/hk/hk-021-fixed-kernel-memory-audit-closure-after-hk-006-b4c995fc")
enum DecisionHK021FixedKernelMemoryAuditClosureAfterB4C995FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Fixed kernel-memory audit closure: after HK-006 through HK-020 every fixed table whose occupancy is controlled by a live process is charged, and all remaining fixed boot-time storage is kernel slack or foreign-lane ownership. Unoccupied capacity in handle tables, object pages, wait queues, timer tables, observer registries, job tables and propagation slots is not process memory; the time page, wait buckets and jetsam ledger are global infrastructure no live process can release; scheduler thread slots in `BootstrapCPU` are fixed per-thread kernel memory but their type and occupancy rules are private to the scheduler lane, which must expose or charge them there; GPU memory enters footprint only when a real hosted GPU composition exists.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 closes the footprint definition with kernel memory, so the sweep needed an explicit termination rule rather than infinite audit. Charging unused fixed capacity would double-count slack every process merely shares by existing, and charging global boot infrastructure to whichever process happens to trigger its first use would be creator-owner accounting. The scheduler boundary is honest non-action: inventing a stride or occupancy rule outside the owning lane would be exactly the spec violation the sweep exists to remove.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1004, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
