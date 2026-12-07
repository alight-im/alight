import DocKit

/// DocKit conversion of `BO-131` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-131 — UEFI runtime-service admission binds checksum validation to the immutable handoff…", path: "tarwin/decisions/bo/bo-131-uefi-runtime-service-admission-binds-checksum-validation-2e586423")
enum DecisionBO131UefiRuntimeServiceAdmissionBindsChecksum2E586423 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        UEFI runtime-service admission binds checksum validation to the immutable handoff memory ownership evidence before the one-shot caller exists. `UEFIRuntimeServiceTable` carries the exact physical extents of both checksum-covered tables and rejects overlapping checksum-valid system and runtime tables as `overlappingRuntimeServiceTables`; `EarlyBootComposition.admitUEFIRuntimeServices` requires the same pinned map bytes at the immutable block's admitted map address before binding, and the binder rewalks every descriptor rather than trusting an earlier parse: short bytes are substitution evidence, malformed or incomplete bytes are mutation evidence, any overlap of either full table with allocator-usable memory is terminal before coverage questions, and incomplete coverage is exact non-allocator backing evidence. Every nonzero callable entry point other than the forbidden virtual-mode transition pair must be inside readable firmware-runtime-code memory, with allocator memory named first as ownership corruption. Admission copies only the entry addresses into fixed proof storage and changes no composition state until both total table validation and ownership validation succeed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A checksum-valid table is evidence only about bytes, not about ownership: without binding the tables to immutable handoff memory, the serialized caller could execute allocator-owned or unbacked memory merely because a checksum-valid table named it. Rewalking the descriptors at bind time makes substitution and mutation exact evidence rather than a trusted pointer shape (UEFI 2.10 §4.5 and §7.2, with BO-110).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 127, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
