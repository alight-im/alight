import DocKit

/// DocKit conversion of `MM-228` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-228 — The malformed-input target for Memory system calls fuzzes a normalized operation…", path: "tarwin/decisions/mm/mm-228-the-malformed-input-target-for-memory-system-calls-abd4a1e2")
enum DecisionMM228TheMalformedInputTargetForMemoryABD4A1E2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The malformed-input target for Memory system calls fuzzes a normalized operation lattice rather than only random wire bytes. Each input decodes to a bounded sequence of create/write/read/resize/copy-on-write-slice/map/protect/unmap operations whose sizes, addresses and object choices are reduced into ranges the fixed harness can always satisfy; its oracle is an independent byte model of the objects. Valid normalized operations must succeed and preserve bytes, resize growth must be zero-filled, copy-on-write snapshots must not alias either direction, a mapping must query back its exact base, extent, protection, object and offset and disappear when unmapped, while truncated arity and handle zero remain exact negative gates.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 requires coverage-guided malformed-input fuzzing of system-call surfaces, but it does not define the memory oracle. Purely random call bytes almost always stop at argument validation and cannot explore interleavings deep enough to detect data corruption. Normalization makes a refusal or byte mismatch a kernel defect rather than a harness artifact, while the explicit malformed gates retain negative-input coverage. `MemoryFuzzTests` proves the seeded operation classes and runs mutated sequences through the real `MemorySyncCalls` provider.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2701, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
