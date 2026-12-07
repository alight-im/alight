import DocKit

/// DocKit conversion of `ST-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-067 — A File of a file-system server's volume carries the Map right and is cached in memory…", path: "tarwin/decisions/st/st-067-a-file-of-a-file-system-server-s-5fc19fc7")
enum DecisionST067AFileOfAFileSystem5FC19FC7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A `File` of a file-system server's volume carries the Map right and is cached in memory objects by the same `KernelFileMemory` versions and `TrfsFilePager` as a TRFS file, replacing ST-066 (c). (a) A server version has no snapshot (`FileMemoryVersion.root` is nil); its size is what `getAttributes` answers when the mapping is made. (b) `KernelFilePageStore.load` fills a page with reads of the server at fault time; bytes the server's file no longer has are zeros, and a failed request scrubs the frame and fails the fault. (c) A written page is stored with one `getAttributes` and one `write`, only the bytes below the server file's current size: a mapping never makes the file longer. (d) File calls flush a file's written mappings first, a File call that changes the file ends the version for new mappings, and a resize or truncating open below a mapped version's size answers `Busy`, all as on TRFS (ST-063). (e) Unlike a TRFS version, a page of an old version that was not yet cached shows the file as the server has it when the fault comes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.5 says the kernel caches server data in memory objects. A.5 has no snapshot or version operation, so the kernel cannot pin old contents it has not read; reading at fault time is the only behavior that needs no unbounded copy at map time. Asking the size before a write-back is what keeps a page past a shortened file's end from growing the file again; it costs one request a written page.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2553, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
