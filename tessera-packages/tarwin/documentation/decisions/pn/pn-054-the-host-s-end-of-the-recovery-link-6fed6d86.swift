import DocKit

/// DocKit conversion of `PN-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-054 — The host's end of the recovery link is in this package: library TarwinRecoveryHost and…", path: "tarwin/decisions/pn/pn-054-the-host-s-end-of-the-recovery-link-6fed6d86")
enum DecisionPN054TheHostSEndOfThe6FED6D86 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The host's end of the recovery link is in this package: library `TarwinRecoveryHost` and tool `tarwin-recover`, hosted Swift (they allocate and use the C library; nothing of them is in a kernel). `RecoveryHost` is generic over a byte stream and makes exactly the program's six requests. It decides nothing about a train: it serves the bytes the device asks for from a `HostTrainSource` and answers `trainUnavailable` when it has none. An exported artifact is kept only when the bytes received number what `artifactBegin` announced and their SHA-256 equals `artifactEnd`'s; the verdict sent to the device is whether the store kept it. After a failed request the host is unsettled, and the next request first asks `status` (up to three times), answering a `trainRead` still in flight with `trainUnavailable` and an `artifactEnd` with "not kept", and passing over a duplicate `statusAnswer`. A device whose announced payload limit is more than the host accepts (16 MiB by default) is not served, and a credential longer than the device's limit is not sent. The credential is copied only into the outgoing frame and zeroed there when `erase` returns, whatever the outcome; `tarwin-recover` reads it from standard input with echo off into a buffer it zeroes, never from the command line or the environment. `FileDescriptorStream` is both a host stream and a `RecoveryLink`. A device is named by a path (opened read-write without becoming the controlling terminal and, if a terminal, put in raw mode with no flow control) or `unix:<path>`. A train is a directory of `manifest`, `manifest.signature`, `boot-set`, `boot-set.signature`, `system.delta`; an export directory gets `panic-record`, `kernel-dump`, `measurement-log`, `slot-state`, `recovery-log`, each written as `<name>.partial` with mode 0600, synchronized, and renamed only when kept. Exit status 0 means the device did all that was asked, 1 that it did not, 2 a usage error or an unreachable device.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 gives recovery its capabilities but a device in recovery has no user interface of its own in this package: without the other end nothing can ask for them, and the tests' model host proved the program only against a model of its peer. The host is kept as incapable as PN-053 makes the cable: it supplies bytes and stores bytes, and every decision (signatures, versions, what may be exported) stays on the device. Digest-checked keeping means a diagnostic file on the host is either the device's bytes or absent, and the device's own account (`exported`) agrees with the host's. Settling by `status` makes every command safe to run again after a cable fault without restarting the device. A credential on a command line is visible to every process on the host and in shell history. Mode 0600 because a kernel dump holds whatever was in memory. The file names are plain files, not a new container format, so a train directory is what `tarwin-update`'s artifacts already are.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2818, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
