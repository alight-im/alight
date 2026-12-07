import DocKit

/// DocKit conversion of `VM-073` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-073 — Migration byte-stream reception is split into bounded envelope framing and authenticated acceptance.", path: "tarwin/decisions/vm/vm-073-migration-byte-stream-reception-is-split-into-bounded-30b43c4a")
enum DecisionVM073MigrationByteStreamReceptionIsSplit30B43C4A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Migration byte-stream reception is split into bounded envelope framing and authenticated acceptance. `MigrationAuthenticatedEnvelopeAssembler` accepts arbitrary transport chunk boundaries, validates only the fixed TVMA header grammar needed to find each self-delimiting envelope, yields the complete envelope bytes unchanged and becomes permanently failed after malformed grammar because a byte stream has no resynchronization position. It buffers at most the bounded incomplete envelope, rejects a truncated end-of-stream, and performs work proportional only to bytes supplied. Authentication, canonical decoding, sequence ownership and application effects remain in VM-034's acceptance operations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires live migration but does not specify how self-delimiting authenticated frames are recovered when the confidential host-to-host channel does not preserve write boundaries. Framing must not authenticate or apply anything by itself, yet acceptance cannot begin until exactly one complete envelope is present. Keeping this as a separate bounded reassembly layer preserves the rule that no unauthenticated byte causes migration state while making partial and concatenated transport writes ordinary input rather than transport violations.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 318, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
