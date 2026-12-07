import DocKit

/// DocKit conversion of `ST-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-030 — A.5 preserves LibTessera's append sentinel: a write request with offset UInt64.max…", path: "tarwin/decisions/st/st-030-a-5-preserves-libtessera-s-append-sentinel-a-3076b94a")
enum DecisionST030A5PreservesLibtesseraSAppend3076B94A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A.5 preserves LibTessera's append sentinel: a `write` request with offset `UInt64.max` appends at the server's serialized current EOF. The sentinel is part of the server protocol rather than being resolved by the kernel mount, because only the server can serialize its mutable EOF for a network or host-backed volume. Host-folder writes use `O_APPEND` and report the consumed byte count like positional writes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `File.write` defines `UInt64.max` as append atomically. If the kernel mount first read attributes and substituted a numeric offset, a concurrent append could overwrite or interleave at a stale EOF; a server-local sentinel is the smallest boundary that can implement the required atomic position reservation for every user-space filesystem.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1388, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
