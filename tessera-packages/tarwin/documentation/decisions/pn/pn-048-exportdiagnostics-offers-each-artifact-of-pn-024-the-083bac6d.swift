import DocKit

/// DocKit conversion of `PN-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-048 — exportDiagnostics offers each artifact of PN-024 the session permits, in order…", path: "tarwin/decisions/pn/pn-048-exportdiagnostics-offers-each-artifact-of-pn-024-the-083bac6d")
enum DecisionPN048ExportdiagnosticsOffersEachArtifactOfPn083BAC6D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `exportDiagnostics` offers each artifact of PN-024 the session permits, in order, independently: an artifact the device does not hold is reported absent, one that fails to read or write is abandoned at the sink and reported failed, and the rest still go. Each is streamed through caller memory with the SHA-256 of the bytes sent given at its end. The slot-state artifact is produced by the export, not the source: a 48-byte little-endian record with magic `TSLS`, revision 1, flags (slot state readable; slot A's, slot B's boot set verifies), protected slot state in `tarwin-boot`'s 16-byte encoding, the anti-rollback floor and each slot's security version. Export reads only; the panic record stays for the next normal boot's logger service.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 "export diagnostics" names no format or transport. A support export is most needed when part of the device is unreadable, so one bad artifact must not cost the others; the digest lets the receiver check what arrived. §28.4 gives the panic record to the logger service, so recovery must not consume it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2812, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
