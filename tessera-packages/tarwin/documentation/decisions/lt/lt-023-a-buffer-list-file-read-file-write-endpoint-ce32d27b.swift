import DocKit

/// DocKit conversion of `LT-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-023 — A buffer list (File.read, File.write, Endpoint.send, Endpoint.receive, and the list a…", path: "tarwin/decisions/lt/lt-023-a-buffer-list-file-read-file-write-endpoint-ce32d27b")
enum DecisionLT023ABufferListFileReadFileCE32D27B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A buffer list (`File.read`, `File.write`, `Endpoint.send`, `Endpoint.receive`, and the list a `Datagram` points at) is encoded 16 bytes an entry: the address in the first eight, the length in the next eight, both little-endian.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md gives a buffer list no kernel layout. LibTessera.md section 2.1 lists `Buffer` at 24 bytes, but that column is the width of its representation in a Kira caller (a pointer and a 16-byte `UNumber`), and the same section says the records the library encodes into caller memory keep their byte layout; a kernel word is 64 bits, so a length is eight bytes. `TarwinKernelCalls.EndpointIoCalls` and `FileIoCalls` validate a list as `count * 16` bytes at entry. `TarwinNet.EndpointCalls` reads 24 bytes an entry; that disagreement between two kernel readers is recorded in `spec-audit.md` section 31.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2195, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
