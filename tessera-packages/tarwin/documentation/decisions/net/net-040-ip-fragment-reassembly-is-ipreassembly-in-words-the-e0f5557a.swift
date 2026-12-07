import DocKit

/// DocKit conversion of `NET-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-040 — IP fragment reassembly is IpReassembly, in words the owner supplies…", path: "tarwin/decisions/net/net-040-ip-fragment-reassembly-is-ipreassembly-in-words-the-e0f5557a")
enum DecisionNET040IpFragmentReassemblyIsIpreassemblyInE0F5557A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IP fragment reassembly is `IpReassembly`, in words the owner supplies (`storageWords(maxDatagrams:)`): a keyed index of the datagrams in progress (a `FlowTable`, keyed from the owner's entropy) and one fixed record per datagram holding the whole payload area (payload by offset from its start, the first fragment's header at its end), a bitmap of the 8-byte units received and a bitmap of the units where a fragment began. A completed datagram is written into the caller's `PacketWriter`. Overlap is found in the bitmaps: a fragment is an exact repeat when its units are all held, one fragment begins at its first unit and none inside, and the bytes match; any other overlap discards the datagram. Completion needs no walk: fragments never overlap, so bytes held equal to the end, with nothing past it, is the whole datagram. Datagrams expire off a list in arrival order. Three behaviors differ from the array form it replaces: a refused fragment (`full`) changes nothing, where the first header or the end used to be kept; a last fragment that ends before bytes already held discards the datagram at once instead of leaving it to time out; an IPv6 datagram is (source, destination, identification), without the next header. `IpReassembler` (owning the words and the output area) stays in `LegacyArrayForms.swift` while the pump allocates.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-036: no allocation, and a fragment must cost its own length however many fragments or datagrams are held; the array form walked every held fragment per arrival, which an attacker sending 8-byte fragments makes quadratic. A record is about 68 KiB, so the default 64 datagrams reserve 4.3 MiB of address space, touched only as fragments arrive. RFC 8200 §4.5 names an IPv6 datagram by source, destination and identification and takes the next header from the first fragment. A refusal that mutates would let a fragment that was not kept still decide the datagram's end.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1943, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
