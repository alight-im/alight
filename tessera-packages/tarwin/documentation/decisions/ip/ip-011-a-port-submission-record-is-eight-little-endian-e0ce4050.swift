import DocKit

/// DocKit conversion of `IP-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-011 — A port submission record is eight little-endian u64 lanes stored as sixteen u32 words…", path: "tarwin/decisions/ip/ip-011-a-port-submission-record-is-eight-little-endian-e0ce4050")
enum DecisionIP011APortSubmissionRecordIsEightE0CE4050 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A port submission record is eight little-endian u64 lanes stored as sixteen u32 words: key, opcode-plus-reserved-flags, object handle, deadline, then four operation arguments. The reserved flags and every unused argument are zero. Opcode bits 24...31 are a backend namespace (zero for the core object operations here) and bits 0...23 the operation, so subsystems sharing one ring cannot collide. Core opcodes are signal wait, timer set/setPeriodic, channel write/read and channel call. Signal, timer and ordinary channel operands are inline; Channel.call instead names an exact 64-byte parameter block holding request/response buffer and handle-list addresses and counts, because those operands cannot fit in one fixed submission record. Parsing is total and copies operands before use; user-range, rights and pin validation remain composition responsibilities.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 10.5 requires 64-byte operation records but Appendix A.4 leaves each protocol's entry format unspecified. A fixed common header gives every backend the completion key, target object and operation-timeout lane without variable-length ring entries; the lane is Channel.call's public deadline and must be zero for operations whose surface has no deadline. The separate call parameter block is the narrowest way to preserve the public Channel.call shape without making the ring record larger than the specified 64 bytes; zeroing reserved fields lets malformed shared memory fail closed instead of becoming implicit ABI, and explicit namespaces keep independent backend operations unambiguous in one ring.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 687, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
