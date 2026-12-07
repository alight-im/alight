import DocKit

/// DocKit conversion of `LD-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-014 — Compose x64/RV64 and AArch64 protection planning, trap/unwind validation, segment…", path: "tarwin/decisions/ld/ld-014-compose-x64-rv64-and-aarch64-protection-planning-trap-d7cc4209")
enum DecisionLD014ComposeX64Rv64AndAarch64ProtectionD7CC4209 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Compose x64/RV64 and AArch64 protection planning, trap/unwind validation, segment staging and binding application before execution. Binding tables run in TLD1 order after validating storage, exactly writable file-backed PT_LOAD bytes are snapshotted into caller storage, and those bytes are restored when any table fails. Full installation takes proof-carrying placement and TLS reservations matched to the exact image, while low-level appliers still receive only arithmetic. AArch64 composition uses the established process-key signer and one caller scratch buffer partitioned in table order. Protection scratch remains four typed caller-owned ranges.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.2 requires randomized placement, relocation, import, runtime, dispatch, TLS and feature initialization before execution, then relocated data read-only, but does not define a cross-table transaction representation or protection-scratch layout. Their destinations are disjoint after validation, so table order is observable only through failure atomicity; caller-supplied rollback storage avoids allocation and invented encoding. Planning before staging makes malformed protection storage fail without touching the image.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 537, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
