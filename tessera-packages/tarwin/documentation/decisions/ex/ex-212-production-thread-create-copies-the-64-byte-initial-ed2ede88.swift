import DocKit

/// DocKit conversion of `EX-212` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-212 — Production Thread.create copies the 64-byte initial thread control block once into…", path: "tarwin/decisions/ex/ex-212-production-thread-create-copies-the-64-byte-initial-ed2ede88")
enum DecisionEX212ProductionThreadCreateCopiesThe64ED2EDE88 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Production `Thread.create` copies the 64-byte initial thread control block once into kernel scratch and validates TVISA's invariant wire words before creating any thread resource: offset zero must be the control block's own address and the reserved words at offsets 48 and 56 must be zero. A copy fault is `InvalidArgument`. The runtime, library, protector, stack-limit and shadow-stack words are not otherwise constrained by the call layer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §19 makes the control block the thread-pointer layout and fixes those invariant words, while the contents are user memory that can change concurrently. Copying once avoids validating a changing user object word by word; checking only the invariant words preserves the runtime and library owners' mutable layout state. The refusal happens after register-decided geometry and before allocation or memory-map preparation, so malformed input cannot consume thread, stack or context resources. Tests: `ThreadCreationTests.testCreateValidatesInitialControlBlockContentsBeforeContext`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 250, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
