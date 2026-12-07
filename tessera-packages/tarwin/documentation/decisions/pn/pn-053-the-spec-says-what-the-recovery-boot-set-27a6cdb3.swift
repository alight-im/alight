import DocKit

/// DocKit conversion of `PN-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-053 — The spec says what the recovery boot set can do (§30.3) but not how it is asked.", path: "tarwin/decisions/pn/pn-053-the-spec-says-what-the-recovery-boot-set-27a6cdb3")
enum DecisionPN053TheSpecSaysWhatTheRecovery27A6CDB3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The spec says what the recovery boot set can do (§30.3) but not how it is asked. The recovery kernel runs `RecoveryProgram`, which serves a host over a `RecoveryLink` (an ordered byte stream: a USB function, a serial port) with six requests and no others: `status`, `recover`, `erase`, `continueErase`, `export`, `restart`. A frame is 16 bytes of header ("TRCV", kind, revision 1, 16 bits zero, payload length, CRC-32C of the first twelve header bytes and the payload, little-endian) and a payload no longer than the frame memory the composition gives, which `status` reports. The device answers each request with one answer frame or `rejected` (malformed, too long, checksum, unknown kind, unexpected). The host is a train source and a diagnostic sink and nothing more: inside `recover` the device asks for train bytes (`trainRead`) for a slot whose carried source returns no manifest, and what arrives goes through `restoreSlot`'s authentication unchanged; inside `export` each artifact is `artifactBegin`, `artifactData`, `artifactEnd` with its SHA-256, and counts as exported only on the host's `artifactVerdict`. `trainUnavailable`, a damaged train frame or a lost link interrupts the recovery; the answer names slot, artifact and offset and the next `recover` continues. `restart` is refused while an erase step is pending. Bytes that do not begin a frame are skipped one at a time until "TRCV"; a frame longer than the device accepts is rejected and its payload is then skipped the same way. Frame memory is split: the last 64 bytes frame what the device sends and awaits mid-request, the rest holds requests, answers and data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A recovery kernel with a debugger-like or shell-like interface would be a way around every rule of the session; a closed set of requests that map one-to-one onto §30.3's capabilities is not. The host cannot make the device install anything `tarwin-update` would refuse, because it supplies bytes, never decisions. The export hands `exportDiagnostics` the data area as scratch, so artifact bytes are framed where they were read and never copied; the control area is separate because that scratch already holds an artifact's bytes when `begin` must be sent. A credential must not outlive its check (§30.3 erases "after confirming the user's credential", the secure element is the only thing meant to see it), so its bytes are zeroed before the answer is sent, also in a refused frame. CRC-32C because a cable is not reliable and a corrupted `erase` or `recover` must do nothing; it guards against accident only, authenticity is the train signatures'. A device restarted mid-erase would hold user data blocks with nothing left to say so.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2817, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
