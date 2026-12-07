import DocKit

/// DocKit conversion of `EX-210` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-210 — Thread-control-block creation validation separates the kernel-owned input address from mutable TCB contents.", path: "tarwin/decisions/ex/ex-210-thread-control-block-creation-validation-separates-the-5d442a18")
enum DecisionEX210ThreadControlBlockCreationValidationSeparates5D442A18 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Thread-control-block creation validation separates the kernel-owned input address from mutable TCB contents. The address must be 64-byte aligned, readable and writable user data, wholly inside the user range, and disjoint from the new thread's stack and guard; adjacency is not overlap. An initial TCB's wire evidence requires only the self pointer at offset zero and zero reserved words at offsets 48 and 56; other fields are layout values validated by their owning runtime/stack rules. A thread switch must publish the destination thread's TCB address, and keeping the source value or publishing an unrelated value is a distinct violation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §19 fixes the 64-byte layout, alignment and field offsets, while Tarwin §11.3 makes the thread pointer a per-thread TCB address. It does not say which access permissions the kernel checks or how overlap with the stack is classified. Because libtirrt and LibTessera both write TCB state, read/write data is the smallest access that can satisfy the contract. Contents are mutable user state, so the kernel cannot treat every field as immutable creation input; the self and reserved words are the only layout invariants the specification itself fixes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3023, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
