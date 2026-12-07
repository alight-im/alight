import DocKit

/// DocKit conversion of `VM-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-033 — tvmm migration memory and stopped-state frames travel inside a revision-1 TVMA…", path: "tarwin/decisions/vm/vm-033-tvmm-migration-memory-and-stopped-state-frames-travel-a81cdf99")
enum DecisionVM033TvmmMigrationMemoryAndStoppedStateA81CDF99 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm migration memory and stopped-state frames travel inside a revision-1 `TVMA` authenticated envelope: a fixed 32-byte little-endian header carrying stream (memory or stopped-state), direction, epoch, exact sequence, flags and inner-frame length, followed by the complete canonical inner frame and a 32-byte HMAC-SHA256 tag over a domain separator, the header and the frame. Payloads remain bounded by the larger canonical revision-1 frame (1 MiB plus the 44-byte memory header); authentication and constant-time tag comparison complete before inner-frame decoding, and the envelope position must equal the canonical frame's own epoch and sequence so a valid frame cannot be transplanted. The control plane provisions one fresh 256-bit key per migration attempt; stream and direction labels are cryptographically bound rather than separate key schedules. This layer is authentication only, not key exchange or confidentiality, which remain properties of the host-to-host migration control channel.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires live migration but does not choose peer authentication or protection against frame transplantation. The memory and stopped-state wires already carry strict epoch/sequence positions and canonical payloads, so the narrow missing boundary is cryptographic authentication of exactly those bytes. Binding stream, direction and duplicated position prevents memory/state substitution and reflection even if a control-plane mistake reuses key material, while fixed bounds keep parsing cost independent of migration history. Keeping key agreement and encryption outside this layer avoids inventing a second control-plane security protocol; tvmm must not silently claim those properties when only integrity and authenticity are specified here.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1896, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
