import DocKit

/// Conceptual documentation of Tarwin's IPC channels: the wire format,
/// bounded queues and their backpressure signals, copy-on-write transfer of
/// large payloads, handle movement between tables and the charging of queued
/// bytes to their writer.
///
/// Converted from the channel sections of
/// `tessera-packages/tarwin/tarwin-ipc/README.md` with the channel decisions
/// of `docs/decisions.md`; the markdown originals remain canonical until the
/// DocKit pipeline renders this tree end-to-end.
@DocPage(title: "Tarwin IPC channels", path: "tarwin/ipc/channels")
enum IPCChannels {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A channel is a bidirectional, message-oriented pair of queues carrying the messages of LibTessera's IPC wire format: up to 64 KiB of bytes and up to 64 handles a message. Writing copies the bytes once into the kernel's message buffer (or, for messages of 16 KiB or more whose buffers are page-aligned, transfers the pages copy-on-write) and moves the handles, with their rights, out of the sender's table. This page is the transport half of section 16.1; the call half is `tarwin/ipc/synchronous-calls`.
        """#)

        DocText("Queues and backpressure").docHeading(1).tocID("queues")

        DocText(#"""
        Each direction of a channel pair is one FIFO (`ChannelQueue` in `TarwinIPCChannels`): lengths, payload bytes and handle grants in storage the owner supplies, with ring positions advanced by a conditional subtraction rather than a division. A queue is bounded in messages (default 1,024, never more than 65,536) and in bytes; smaller quotas may be supplied by the job. A full queue refuses a write with `ShouldWait`, and the end asserts `WRITABLE` when space frees, so a writer that may sleep waits on the signal rather than polling.
        """#)

        DocText(#"""
        The byte accounting that drives backpressure is logical, not mechanical: `usedBytes` counts the payload bytes queued in both copied and copy-on-write messages, because LibTessera's channel byte quota is a transport contract, while the circular kernel-copy occupancy is only the storage the copied bytes happen to occupy. A copy-on-write message therefore consumes quota exactly as a copied one does, and freeing it frees the writer's budget in the same operation.
        """#)

        DocText(#"""
        Transport preflight (`canWrite`) answers whether the bounded queue itself can accept a message without moving or consuming anything; handle validation is a separate exact-batch operation. The batch is preflighted after reserving and before moving anything, so failure leaves no visible handle in either table: a write either moves every handle or moves none. Copy-on-write capture, where the payload is large enough to use it, is prepared outside the object locks and consumed exactly once by the channel commit.
        """#)

        DocText("Handle movement").docHeading(1).tocID("handles")

        DocText(#"""
        Handles travel with their rights. Moving them out of the sender's table is part of the write's commit, so a message in flight is never a second owner of what it carries, and a message destroyed unread closes what it held rather than leaking it. Launcher startup preloads require Transfer on every source handle even though the privileged write does not require Transfer on the child's bootstrap channel (decision IP-004): the kernel-mediated destination does not make the source capability irrelevant, and whole-batch preflight avoids partially moving a startup list.
        """#)

        DocText(#"""
        The kernel reads and writes handle arrays as words, so a nonempty handle array's address must be eight-aligned; an empty array performs no access and its address is never examined. A misaligned array is malformed input: the system call refuses it with `InvalidArgument` before any user memory is captured and a ring record completes with it. Nothing is sent and no completion is owed beyond that refusal.
        """#)

        DocText("Copy-on-write transfer").docHeading(1).tocID("copy-on-write")

        DocText(#"""
        Messages of 16 KiB or more whose buffers are page-aligned do not copy through the kernel's buffers at all: their pages move copy-on-write, captured from the sender's address space and transferred to the receiver's. The capture geometry and the memory-manager composition live in `tarwin-ipc/large` and are the subject of `tarwin/ipc/large-messages`. At the channel layer the boundary is `ChannelPageTransfers`: the queue carries a capture token per message slot, the commit consumes the operation's one prepared capture exactly once, and the finish of the operation releases the preparation state even when the write was cancelled or the queue refused it.
        """#)

        DocText(#"""
        A queue that carries capture tokens can never be drained through the copy-only compatibility path: encountering a copy-on-write message there is a composition invariant failure, because those pages belong to the memory manager and only the transfer owner can read or release them. The copy-on-write size range is the one place a channel operation may sleep inside memory machinery, which is why capture is prepared before the channel commit work rather than inside it.
        """#)

        DocText("Whose memory a queued message is").docHeading(1).tocID("accounts")

        DocText(#"""
        A process's footprint includes the kernel memory charged to it, IPC buffers among them (sections 13.13 and 14.5). `ChannelBufferAccounts` keeps one account per process slot: the bytes that process has written into channel queues and that have not left them. A message is charged to its writer when it is copied in and given back when it is read, discarded or destroyed with the receiving end. A message moved as copy-on-write pages is not charged here, because those pages are the memory manager's.
        """#)

        DocText(#"""
        A composition that wants the figure gives the kernel channel space an account table and one word of storage per queued message, opens an account when a process is created and closes it when the process is gone, and sets the stamp on that process's channel and service contexts. The account's bytes are then part of the kernel memory the footprint counts. The stamp carries a generation, so a message that outlives its writer is never taken from the next process to use the slot. Charging and releasing each touch one account; `ChannelBufferAccountBenchmarkTests` measures a charged write and read with 16 and with 16,384 accounts open.
        """#)

        DocText("Closing").docHeading(1).tocID("closing")

        DocText(#"""
        Closing is deferred. The close hooks only queue an end, and settlement shuts its queues, drops unread handles and tells the peer outside the releasing path's locks, so channels sent through channels are torn down without recursion. A destroyed channel's slot returns to the pool after the object space's read epoch. The peer of a closed end sees `PEER_CLOSED` at once because the kernel context settles pending closes before a call returns; the kernel also settles and reclaims from its timer tick while closes or retired slots are outstanding.
        """#)

        DocText(#"""
        The ordering rules are the transport contract of section 16.1: a channel is an ordered queue, so nothing is ever taken from the middle of it, and a message at the head that a caller cannot consume stays queued, in order and with its handles. This is what makes a blocking `Channel.call`'s reply discipline (it waits behind whatever is ahead of its reply) a correct use of the channel rather than a reordering.
        """#)

        DocText("Validation").docHeading(1).tocID("validation")

        DocText(#"""
        Channel behavior is pinned by the portable tests of `TarwinIPCTests` (queue, pair, transfer and response-handle suites), by the kernel composition tests of `TarwinIPCKernelTests` (the channel space and its calls) and by the conformance guest's `ipc.channel` case on the emulator machines. `ChannelSpaceBenchmarkTests` measures a channel's whole life — create, write, read, both closes — through the calls with 16 and with 16,384 other channels open, and fails when the second costs more:
        """#)

        DocCode(#"""
        cd kernel
        nice -n 10 swift test -j 2 --filter 'TarwinIPCKernelTests\.ChannelSpaceTests'
        sh check-embedded.sh
        """#, language: "sh")
    }
}
