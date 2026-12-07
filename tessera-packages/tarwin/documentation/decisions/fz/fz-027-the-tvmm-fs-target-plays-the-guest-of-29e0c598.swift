import DocKit

/// DocKit conversion of `FZ-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-027 — The tvmm-fs target plays the guest of one VirtioFS function behind VirtioPCIBridge and…", path: "tarwin/decisions/fz/fz-027-the-tvmm-fs-target-plays-the-guest-of-29e0c598")
enum DecisionFZ027TheTvmmFsTargetPlaysThe29E0C598 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `tvmm-fs` target plays the guest of one `VirtioFS` function behind `VirtioPCIBridge` and is itself the `FileSystemHost`: guest memory, the folder service with four files and a fixed table of handles (one writable, one the service refuses for writing, one resolved read-only whatever was asked, one resolved to file 0, errors that are and are not error numbers, a file ending inside a unit), the pins behind the DAX window, and the interrupt lines. What a frame is owed is the harness's own reading of Virtio 1.3 section 5.11, FUSE 7.34 and VM-015/VM-020 (`FsReference.swift`); the window is kept as a map from alignment unit to (file, offset, writable), and every extent list handed to `installDaxExtents` must expand to exactly that map. Three choices: (1) an unsound frame (short of `fuse_in_header`, length field unequal to the readable bytes, no session to read it by, the wrong queue for its opcode, a one-way message with reply room or the wrong shape, no room for the reply) may break the queue or be answered with an error, but must never reach the service, change the session or be answered with success; error numbers are checked only as nonzero values of the range the wire carries, except that a service error inside that range must arrive unchanged; (2) a mapping request may be refused for lack of extents only when the extents pinned before it plus the ones it can add exceed the device's limit, because the specification does not say how adjacent extents are stored; (3) with a 1.1 MiB guest memory the harness sends a WRITE of the advertised `max_write` and a READ into the advertised `max_pages`, and the device owes both an answer. The transport itself (configuration space, BAR decoding, ring edits) stays with `tvmm-block`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2 makes the guest untrusted and sections 24.2 and 24.3 put folder sharing behind the picker grant, so the properties that matter are that guest bytes never widen what reaches the folder service or which file bytes the window shows. Deriving the window from the frames, not from the device's extent list, catches a stale or widened extent whatever the device's bookkeeping; the handle table makes each refusal reachable from one byte. The size check is the only way to see whether the limits INIT advertises are ones the transport accepts, and it found that neither is (README, open findings). Asserting exact error numbers beyond pass-through would restate constants of the package under test.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2429, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
