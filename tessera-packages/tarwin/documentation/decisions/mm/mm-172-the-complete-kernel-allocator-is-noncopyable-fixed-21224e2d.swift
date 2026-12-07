import DocKit

/// DocKit conversion of `MM-172` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-172 — The complete kernel allocator is noncopyable fixed-composition state, and kcore's…", path: "tarwin/decisions/mm/mm-172-the-complete-kernel-allocator-is-noncopyable-fixed-21224e2d")
enum DecisionMM172TheCompleteKernelAllocatorIsNoncopyable21224E2D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The complete kernel allocator is noncopyable fixed-composition state, and kcore's `KernelAllocator` protocol is explicitly noncopyable so collections can use it in place without implying a copyable heap. Scheduler CPU/job facts, type destruction and MTE entropy enter through noncapturing C-convention function pointers with explicit context; ordinary escaping Swift closures are hosted-test adapters compiled out of Embedded kernel code.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14 makes the allocator a kernel-owned fixed-memory service, while Embedded Swift's no-allocation profile rejects classes and escaping closure storage. A copyable allocator value would falsely suggest that duplicating the value duplicates ownership of the same backing metadata safely. Function-pointer context bindings preserve the exact composition facts without runtime allocation, and making the protocol noncopyable is the interface-wide root fix rather than weakening the allocator's identity.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1523, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
