import DocKit

/// DocKit conversion of `EX-135` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-135 — KernelCallContext also conforms to ObjectPropertyContext and ThreadObjectContext…", path: "tarwin/decisions/ex/ex-135-kernelcallcontext-also-conforms-to-objectpropertycontext-90b3951b")
enum DecisionEX135KernelcallcontextAlsoConformsToObjectpropertycontext90B3951B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelCallContext` also conforms to `ObjectPropertyContext` and `ThreadObjectContext`: `Object.setName`, `Object.info` and `Thread.id` resolve the handle inside the read epoch with a reference held for the whole body (one shared `withPinned`). `Object.info` checks `Inspect` and that the topic is the object's own type in the call layer, then asks `CallMachine.objectInfo` for the record; a topic of another type is `Unsupported`, as in the hosted kernel.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 9.5 makes a topic per object type, so the record belongs to the package that owns the type, and the call layer cannot name those packages without depending on all of them; the handle, right and type checks are the same for every type and belong in one place.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 925, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
