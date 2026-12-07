import DocKit

/// DocKit conversion of `NET-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-059 — TarwinNet reads a buffer list (Endpoint.send, sendTo, receive, receiveFrom, and the…", path: "tarwin/decisions/net/net-059-tarwinnet-reads-a-buffer-list-endpoint-send-sendto-bd383f30")
enum DecisionNET059TarwinnetReadsABufferListEndpointBD383F30 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinNet` reads a buffer list (`Endpoint.send`, `sendTo`, `receive`, `receiveFrom`, and the list each `Datagram` of `sendMany` and `receiveMany` points at) at 16 bytes an entry, the layout of LT-023: the address in the first eight bytes, the length in the next eight, little-endian (`bufferEntryBytes`, `decodeBufferVector` in `EndpointCalls.swift`). It read 24 before, taking LibTessera.md section 2.1's width of `Buffer` in a Kira caller for the layout in memory, and refused a list unless eight zero bytes followed each entry. A length above 2^30, a list totalling above 2^31 and a nonzero length at address 0 are refused as before.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md gives the list no layout; LibTessera encodes 16 and `TarwinKernelCalls.EndpointIoCalls` admits `count * 16` bytes at entry, so the stack read past what the entry check had validated and with the wrong stride: a list of more than one buffer was refused or misread (`spec-audit.md` section 31, 'Disagreement between two kernel readers of a buffer list'). The kernel is Swift (TW-023) and a kernel word is 64 bits; there is no 16-byte `UNumber` to carry.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keeping 24 and changing the entry check and LibTessera: three readers changed for a width no caller has. Accepting both strides by inspecting the bytes: a list is then ambiguous whenever the third word of an entry is zero.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1962, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
