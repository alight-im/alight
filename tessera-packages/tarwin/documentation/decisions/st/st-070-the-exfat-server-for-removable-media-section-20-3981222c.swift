import DocKit

/// DocKit conversion of `ST-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-070 — The exFAT server for removable media (section 20.5) is writable…", path: "tarwin/decisions/st/st-070-the-exfat-server-for-removable-media-section-20-3981222c")
enum DecisionST070TheExfatServerForRemovableMedia3981222C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The exFAT server for removable media (section 20.5) is writable (`trfs/Sources/TarwinExFAT/FileSystem.swift`, `ExFatFileSystem`, served by `ExFatFileServer`); the spec names the format and not what of it is served. (a) The request handling of a writable volume is one generic type, `WritableRequestHandler` over the `WritableVolume` protocol (`trfs/Sources/TarwinReadOnlyFS/Writable.swift`), which FAT (ST-069) and exFAT both are; `FatFailure` is now a name for the shared `FsFailure`. (b) Nothing is read ahead of need: mounting checks both boot regions, finds the allocation bitmap and the up-case table in the root directory and reads the table; the bitmap and the allocation table are read through bounded caches of blocks (256 each), a directory when first named, a file's clusters when first used. A stream the format stores without a table chain is kept as one run whatever its length; streams are kept as runs of adjacent clusters. (c) New clusters are taken from the one after the stream's last where free, so a file written alone stays without a chain; when it cannot, every cluster of the stream gets its table entry before the entry set says the stream has a chain. (d) Write order, the only crash protection the format has: clusters are marked in the bitmap before anything names them and cleared after nothing does; a set's flags, first cluster, lengths and checksum change in one write, for which every set written here has its first two entries in one sector (a slot at a sector's end is skipped and, past the end mark, written as an unused entry); a new set's first sector is written last and a removed set's first. A cut leaves at worst marked clusters without an owner, a chain one link longer than the length that covers it (between the link and the entry, which readers stop at), or, inside a rename, both names for the same data. (e) The volume carries the format's VolumeDirty flag from its first change until `sync`; a volume found with it or with MediaFailure is mounted read-only and never repaired. (f) ValidDataLength is honoured: a file made longer costs no writes of zeros, bytes past it read as zeros, and a write past it zeroes the gap first. (g) Names are compared through the volume's own up-case table; new names follow the rules of ST-069 (reserved characters, no trailing dot or space) and the wire's 255 bytes. Entry sets with secondary entries after the name (vendor extensions) are read, and carried by a rename where the set has room. Sets that are damaged or cannot be named on the wire are not listed and keep their directory non-empty. A directory holds at most the format's 256 MiB. (h) Only single-table volumes (NumberOfFats 1) are mounted; TexFAT is not. The eager read-only `ExFatVolume` stays: the fuzz harness uses it and the tests use it as a second reader.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Removable media above 32 GiB are exFAT by default, so a read-only exFAT server leaves most cards and sticks unusable. Verified in `FATTests.WritableExFatTests` against exfatprogs (its `mkfs.exfat` makes the volumes at three cluster sizes, its `fsck.exfat` finds ours consistent) and against `ExFatVolume`, which refuses any volume whose bitmap, chains, hashes or checksums disagree (the same tree and bytes), through the kernel's `ServerVolume`, including 2,400 random changes per cluster size against a model with no cluster left marked once every name is removed; `WritableExFatDamageTests` cuts power at every device write of a run of changes (every file outside the interrupted change whole; exfatprogs 1.1.3 mends what it can and truncates nothing, so the longer chain and the doubled rename are reported by it, not repaired) and changes metadata bytes at random; `WritableExFatScaleTests` measures a 64 GiB volume (20,000 names in a directory, a 512 MiB file, two files grown in turns: media requests per operation do not grow). No tool on the test machines writes exFAT, so "we read theirs" is covered only by the macOS `ExFatTests` fixture for the eager reader.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2556, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
