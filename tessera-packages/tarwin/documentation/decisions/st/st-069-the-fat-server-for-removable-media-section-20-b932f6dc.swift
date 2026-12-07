import DocKit

/// DocKit conversion of `ST-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-069 — The FAT server for removable media (section 20.5) is writable and reads FAT12, FAT16…", path: "tarwin/decisions/st/st-069-the-fat-server-for-removable-media-section-20-b932f6dc")
enum DecisionST069TheFatServerForRemovableMediaB932F6DC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The FAT server for removable media (section 20.5) is writable and reads FAT12, FAT16 and FAT32 with VFAT long names (`trfs/Sources/TarwinFAT/FileSystem.swift`, `FatFileSystem`, served by `FatFileServer`); the spec names the format and not what of it is served. (a) Nothing is read ahead of need: a directory is read when first named, a file's chain when first used, the allocation table through a bounded cache of 4 KiB blocks, so a mount reads the same few sectors on any volume. A FAT32 free count comes from the information sector only on a volume found clean and is never used to allocate. (b) The format has no journal, so every change is ordered such that a cut at any write leaves each entry naming clusters of its own: clusters are reserved in the table before anything names them and freed after nothing does; an entry set is written long-name sectors first and removed short-entry sector first; a rename onto an existing name rewrites that name's short entry in one sector. What a cut can leave is reserved clusters no file owns and, for a rename to a new name, both names (the new entry is written before the old is removed, as Linux vfat does). (c) A volume carries the format's in-use mark from its first change to the next `sync` or `flush`; a volume found with the mark or with the error mark is mounted read-only rather than repaired (FAT12 has no mark). After a failed write to the medium the server answers `io` to everything. (d) Names compare by UTF-16 unit under Unicode simple upper-casing, long name and short alias both; a new name may not hold a control character, any of `" * / : < > ? \\ |` or end in a dot or space; a name that is 8.3 with one case per part gets no long entry (case kept in the NT flag byte); other names get a generated alias, numeric tails `~1` to `~4` and then a hash tail. Short names above 0x7F read as code page 437. Entries that cannot be named on the wire (unpaired surrogates, a broken long name with an unreadable short one) are hidden and keep their directory non-empty. (e) A write that meets the end of the volume or 4 GiB − 1 writes what fits and reports it; `setAttributes` to a larger size is all or nothing. Times are stamped from a clock the server is given (the format's first instant without one) in local time as the format has it; an overwrite inside a file defers its time to the next sync so it is one write to the medium. Node numbers are per mount, follow a name through renames and are never reused. The eager read-only `FatVolume` stays for the boot and update paths that read an ESP.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Removable media must be writable to be of use, and the common media are FAT with long names; without a journal the write order is the only crash protection the format allows. Verified against dosfstools and mtools in `FATTests.WritableFatTests` (their `fsck.fat` finds our volumes clean, `mcopy` reads our files, we read theirs; power cut at every device write of a run of changes on all three kinds, repaired by `fsck.fat`, every file outside the interrupted change whole; all through the kernel's `ServerVolume`) and measured by `WritableFatScaleTests` on a 16 GiB volume (20,000 names in a directory, a 512 MiB file: media requests per operation do not grow).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2555, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
