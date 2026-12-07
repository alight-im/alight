import DocKit

/// DocKit conversion of `ST-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-084 — The A.5 allocate request names the file in node and the byte offset in offset; the…", path: "tarwin/decisions/st/st-084-the-a-5-allocate-request-names-the-file-c71b531a")
enum DecisionST084TheA5AllocateRequestNamesC71B531A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The A.5 `allocate` request names the file in `node` and the byte offset in `offset`; the input share is exactly twelve bytes, the length (u64 at 0) and the options (u32 at 8, the values of LibTessera's `AllocateOptions`). Preallocation reserves backing without changing the file's length; a punched hole reads as zeros and frees what backed it; a zeroed range reads as zeros whether or not its backing is freed. The host-folder server performs all three through `fallocate` on Linux with FALLOC_FL_KEEP_SIZE always set, because the wire's preallocation never changes the length the way a bare fallocate would; on macOS zeroing is an ordinary write of zeros inside the file's length, which is exactly its semantics, and the other two answer unsupported. FAT and exFAT answer unsupported for every option. The completion's byte count is zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.5 requires the same File semantics on server volumes and File.allocate has no escape clause the way clone does (a non-sharing filesystem may answer unsupported and the caller copies), so the wire needs the operation itself. Twelve exact input bytes follow the A.5 pattern of small fixed payloads in the input share; the options are the syscall's own values so no translation table can drift. KEEP_SIZE on every mode is the wire's semantics, not the host's default. `HostFolderTests.testAllocate` and `ServerVolumeCallTests.testAllocateOnAServerVolume` cover zeroing, holes, preallocation, the invalid both-options and zero-length requests and the read-only refusal.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2885, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
