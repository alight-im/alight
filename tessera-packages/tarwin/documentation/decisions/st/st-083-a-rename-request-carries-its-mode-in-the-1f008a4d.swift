import DocKit

/// DocKit conversion of `ST-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-083 — A rename request carries its mode in the request's offset: 1 no-replace, 2 replace, 3…", path: "tarwin/decisions/st/st-083-a-rename-request-carries-its-mode-in-the-1f008a4d")
enum DecisionST083ARenameRequestCarriesItsMode1F008A4D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A `rename` request carries its mode in the request's offset: 1 no-replace, 2 replace, 3 exchange, with 0 invalid (Appendix A.5 as amended). Replace displaces an existing destination file or symbolic link atomically, exchange swaps the inode identities of two existing file or symbolic-link names atomically, neither ever displaces a directory, and a directory moves only to an absent destination. The server enforces the mode atomically: the kernel's checks authorize the call and answer cheap failures, and the server's answer is the truth of the change. A backing filesystem that cannot perform a mode answers unsupported rather than emulating it non-atomically. The host-folder server performs no-replace and exchange with `renameat2` (`RENAME_NOREPLACE`, `RENAME_EXCHANGE`) on Linux and `renameatxnp` (`RENAME_EXCL`, `RENAME_SWAP`) on macOS. FAT and exFAT answer unsupported for exchange because a power cut inside the two writes could leave the namespace partially swapped; their no-replace and replace are atomic because one server answers one request at a time and owns its medium exclusively.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 20.5 requires the same capability semantics on server volumes as on TRFS, where rename modes are kernel-enforced atomic operations, but Appendix A.5 named no mode: the wire's replace-on-existing behavior was an accident of the host syscall, exchange was impossible, and no-replace was a kernel pre-check a racing server writer could defeat. Putting the mode in the existing offset field extends the protocol without a new record layout. Server-side atomic enforcement is the only correct enforcement point because the server is the sole writer of its backing filesystem. Tests: `HostFolderTests.testRenameModes` (real filesystem, atomic swap verified through the table), `ServerVolumeCallTests.testRenameModesOnAServerVolume` (through the syscall surface, one request per exchange), `WritableTests`/`FATTests.testRenameModes` (wire modes on FAT).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2884, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
