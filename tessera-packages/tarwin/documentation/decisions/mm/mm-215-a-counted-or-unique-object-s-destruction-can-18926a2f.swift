import DocKit

/// DocKit conversion of `MM-215` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-215 — A counted or unique object's destruction can be run outside the allocator's exclusion.", path: "tarwin/decisions/mm/mm-215-a-counted-or-unique-object-s-destruction-can-18926a2f")
enum DecisionMM215ACountedOrUniqueObjectS18926A2F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A counted or unique object's destruction can be run outside the allocator's exclusion. `AllocatorObjectTable` and `TarwinKernelAllocator` gain `beginRelease`, `beginFree` and `finishDestruction` beside the one-step `release` and `free`. `beginRelease` on the last strong reference, and `beginFree` on a unique object, end the object's life at once (strong count zero, a `destroying` mark in its record) and answer `.destroy(typeID:descriptor:)`; the storage and the job's charge stay until `finishDestruction`, which the caller issues after running the type's destruction. Between the two the pointer can be neither retained, released, freed nor loaded through a weak reference, and dropping its last weak reference does not clear the record. Raw storage is returned by `beginFree` in one step.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 14.1 gives `release` and `free` and says nothing of where the object's destruction runs. In the one-step entries the destructor callback runs inside the allocator's mutation, so with the heap behind a lock a destructor that released or freed what its object owned would take the lock it is under; every kernel object that owns others does exactly that. Ending the life before the destructor runs keeps the weak rule (a load during or after destruction is nil) and makes a second release harmless; keeping the storage until the second half keeps the destructor's reads of the object valid and the charge honest.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2652, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
