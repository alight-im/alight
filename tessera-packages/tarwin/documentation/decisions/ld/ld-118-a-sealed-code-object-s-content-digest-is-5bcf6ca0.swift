import DocKit

/// DocKit conversion of `LD-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-118 — A sealed Code object's content digest is the BLAKE3 root of its bytes (page count times…", path: "tarwin/decisions/ld/ld-118-a-sealed-code-object-s-content-digest-is-5bcf6ca0")
enum DecisionLD118ASealedCodeObjectSContent5BCF6CA0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A sealed Code object's content digest is the BLAKE3 root of its bytes (page count times page size), stored in `Measurement256` with word n holding root bytes 8n to 8n+7 little-endian. Page-in feeds 1 KiB chunk proofs to the same `PageIntegrity` check as image pages; an incomplete, misplaced or mismatching proof invalidates the whole object. The loader's Embedded gate now compiles the whole `TarwinSecurity` module instead of a hand-picked file list.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 requires every executable page to verify through the BLAKE3 tree but does not say which digest a compile-service seal carries. Using the image tree gives sealed and image pages one verification path. The file list had to grow with every security type the loader used; the complete module already passes the same no-allocation gate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1638, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
