import DocKit

/// Conceptual documentation of large-message transfer in Tarwin's IPC: the
/// payload-path planning of section 16.1, copy-on-write page geometry, the
/// memory serialization the capture runs under and the operation-scoped
/// precapture boundary that keeps sleeping memory work out of the commit
/// path of a synchronous call.
///
/// Converted from the large-transfer material of
/// `tessera-packages/tarwin/tarwin-ipc/README.md` and the public
/// documentation of `tarwin-ipc/large` with decisions IP-099 and IP-100 of
/// `docs/decisions.md`; the markdown originals remain canonical until the
/// DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin IPC large messages", path: "tarwin/ipc/large-messages")
enum IPCLargeMessages {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 16.1 gives one payload three transports, and choosing between them is transport planning only (`LargeMessagePayloadPath` in `tarwin-ipc/large`). Up to the copy-on-write threshold, or at an unaligned address, the kernel copies the bytes once into the bounded channel queue. From 16 KiB at a page-aligned address, the page-aligned pages are snapshotted copy-on-write instead of copied. Past the wire format's 64 KiB message limit the payload never enters the channel byte path at all, even partially: it travels as the contents of a Memory object passed as a handle inside an ordinary message. The object-passing path means the payload lives in a Memory object whose handle is one of the message's moved handles; it is not a hidden secondary wire format.
        """#)

        DocText("One object, never a hidden vector").docHeading(1).tocID("one-object")

        DocText(#"""
        Oversized payload planning uses one page-granular Memory object for the whole payload and treats a payload above Tarwin's 2^46-byte Memory-object limit as unrepresentable rather than splitting it across a hidden handle vector or truncating it into a channel message (decision IP-099). Memory object sizes are page-granular, so no byte is split across objects; the last page is partially used when the count is not page-aligned. `LargeMessageWritePlan` carries the exact copy, copy-on-write page geometry, Memory-object geometry or terminal refusal of one write, so a caller plans once and either executes the plan or reports the refusal, with no partial outcomes between.
        """#)

        DocText("Capture geometry").docHeading(1).tocID("geometry")

        DocText(#"""
        Copy-on-write eligibility is the same rule everywhere the question is asked: at least 16 KiB, a page-aligned start, a power-of-two nonzero page size, and the final page may be partial. The capture geometry describes which pages of the payload move as copy-on-write snapshots and which edge bytes, if any, still copy — a payload that starts aligned but ends mid-page moves its whole pages and copies the tail. Because the rule is one rule, a write planned as copy-on-write is never executed as a copy by a different interpretation further down the path, and the conformance pins the boundary cases rather than each layer re-deriving them.
        """#)

        DocText("Memory serialization").docHeading(1).tocID("serialization")

        DocText(#"""
        Capturing copy-on-write pages is sleeping memory-manager work, and the IPC path is built on spin locks that must never be held across it. The composition's answer is `LargeMessageSerialization`: the memory space's serialization mutex, reentrant for a user copy that faults while the call already holds it, acquired before any IPC spin lock in every path this package supplies. `SerializedLargeMessagePrecapturingTransfers` carries the serialization inside the transfer owner, `SerializedLargePortEnterCaller` runs a whole `Port.enter` — including its channel drain — under that serialization while leaving the caller's park outside it, and `SerializedLargeRingPollMachine` does the same for one dedicated polling CPU's turn and drain. A serialization refusal is internal failure and never falls back to locking memory below the IPC locks.
        """#)

        DocText("Precapture").docHeading(1).tocID("precapture")

        DocText(#"""
        A synchronous IPC operation that may park or donate its scheduling context prepares its eligible outbound capture through `largeMessageWithPrecapture` before the operation, with the prepared token consumed exactly once by the first matching capture and released after the operation if no send consumed it (decision IP-100). The prepared transfer value is operation-scoped even when the kernel context temporarily copies its transfer owner: copies share the one frame-owned preparation state, so the token can be consumed exactly once, and an operation that keeps a transfer owner for the next operation keeps the base owner instead.
        """#)

        DocText(#"""
        The rule is applied at each boundary by shape, not by convention. In the copy-on-write size range the sleeping capture of a blocking call's request is prepared before the CPU, handle-table, service and channel commit work; the commit consumes that one preparation, and a refusal before the commit releases it unused. A large `Service.reply` response follows the same rule in both its plain and reply-and-receive forms. The blocking form's start is never wrapped in the memory manager's sleeping serialization because it may direct-switch; the kernel service context performs that preparation itself before the boundary, while `PrecapturedLargeBlockingChannelCallCaller` is the adapter for another blocking context. Reply collection and call cleanup are serialized memory work, and the caller's park is never serialized.
        """#)

        DocText(#"""
        A copy-on-write payload through a port's ring follows the same operation boundary: the drain prepares its capture before pinning and entering the channel pair, the channel commit consumes that capture exactly once, and the operation finish releases the preparation state even when the write was cancelled or the queue refused it. `ChannelPageTransfers` therefore has an operation-scoped preparation boundary as well as its token operations; owners whose captures cannot sleep use the empty default.
        """#)

        DocText("Receiving").docHeading(1).tocID("receiving")

        DocText(#"""
        The receive half mirrors the capture: a copy-on-write message arriving at its reader is transferred into the receiver's address space by the transfer owner, never copied back through kernel storage, and a message destroyed unread releases its capture token through the same owner. The copy-only compatibility caller of the original read and close entries never captures; encountering a copy-on-write message there is a composition invariant failure because that queue must be drained through its owner. This is what keeps exactly one owner able to read or release the pages for the message's whole life.
        """#)

        DocText("Validation").docHeading(1).tocID("validation")

        DocText(#"""
        `large/check-embedded.sh` compiles `TarwinIPCLarge` and the memory-manager kernel modules it joins as freestanding Embedded Swift without allocation for the three targets, so the copy-on-write composition is held to the freestanding boundary as well. The large-transfer benchmarks measure 16 KiB messages through the copy-on-write path, and the serialization and planning tests pin the path selection, the exact page geometry of edge cases and the consume-once discipline of a prepared capture:
        """#)

        DocCode(#"""
        cd large
        nice -n 10 swift test -j 2 --filter 'TarwinIPCLargeTests\.SerializationAndPlanTests'
        nice -n 10 swift test -j 2 --filter 'TarwinIPCLargeTests\.LargeChannelReceiveTests'
        sh check-embedded.sh
        """#, language: "sh")
    }
}
