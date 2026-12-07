import DocKit

/// DocKit conversion of `EX-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-029 — File data-plane wire shapes: read/write take (file, offset, scatter pointer, scatter…", path: "tarwin/decisions/ex/ex-029-file-data-plane-wire-shapes-read-write-take-1ffc02f7")
enum DecisionEX029FileDataPlaneWireShapesRead1FFC02F7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        File data-plane wire shapes: read/write take (file, offset, scatter pointer, scatter count, port, key) with (pointer, length) 16-byte entries capped at 1024; readMemory/writeMemory take (file, offset, memory, memoryOffset, length, port, key); sync/resize/clone 4 words, allocate/lock 6, unlock 3 synchronous, info 2 synchronous writing 48 bytes. Scatter entries and memory-object bounds are validated by the boundary, since validating them requires copies and object state the provider must not touch before rights are proved. A zero port in preflight means the synchronous calls (unlock, info) need no completion port. File.sync, lock and info require no rights bit beyond a valid file handle: the spec attaches no right to them, and a held handle is itself the authority.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes semantics (append marker, short transfers, completion encoding) but not wire shapes or per-call rights for sync/lock/info; the zero-port convention follows handle 0 never being valid.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 711, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
