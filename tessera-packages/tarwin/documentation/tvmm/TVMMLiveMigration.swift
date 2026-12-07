import DocKit

/// Conceptual architecture for TVMM live-migration machine admission and
/// stopped-machine installation.
@DocPage(title: "TVMM live migration", path: "tarwin/tvmm/live-migration")
enum TVMMLiveMigration {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Live migration is not a memory copy followed by a hopeful restart. It is one ownership transfer made up of machine admission, iterative memory precopy, terminal stop-and-copy, exact stopped CPU and device state, source fencing, durable commit evidence and retirement. TVMM implements those as separate small boundaries and then composes them so no layer has to trust a caller's recollection of another layer's state.
        """#)

        DocText("Machine admission").docHeading(1).tocID("machine-admission")

        DocText(#"""
        Admission happens before migration keys or data streams exist. The source offers one canonical `TVMH` machine offer on Tessera's already authenticated host control channel. The offer embeds a `TVMI` immutable machine identity: architecture, RAM size and page shift, maximum guest CPU topology, exact guest feature mask, required-device mask, stopped-state format revision and the monitor's bounded opaque machine-creation configuration. The present CPU population is carried beside the identity because hot-plug changes the shape of the migration transfer, not which machine is being moved.
        """#)

        DocText(#"""
        The opaque configuration is not a loophole. It is how host-specific creation facts such as firmware selection, physical aperture layout, device backing identity and storage placement remain part of machine identity without pretending the portable migration layer can interpret every composer option. Two unlike configurations cannot collapse into one offer merely because their memory size and CPU count match.
        """#)

        DocText(#"""
        A destination evaluates admission in a fixed order: stopped-state revision, architecture, host intersection of the exact guest feature mask, and only then the destination machine composer. The composer is never asked to interpret a machine the host could not execute. Acceptance is a canonical `TVMD` answer bound to the SHA-256 machine identity; a source admission accepts one answer once and rejects an answer for another machine. The same machine identity then becomes the machine digest in migration key provisioning, so admission, HKDF transcript, TVMA authentication and confidential transport all name one machine rather than a loosely related set of parameters.
        """#)

        DocText("Stopped-machine access").docHeading(1).tocID("machine-access")

        DocText(#"""
        TVMM does not give live migration a second stopped-machine contract. Migration uses the same memory and opaque CPU/device state surface as snapshots. The source adapter reads exactly one guest page for each memory-frame request and forwards CPU or device state only for objects inside the admitted shape. The destination adapter validates page alignment and object indexes again at installation, even though the migration receivers have already authenticated and sequenced the frame, because that callback is the point where bytes become machine state.
        """#)

        DocText(#"""
        Revision-one memory and stopped-state streams carry RAM and device control state. They still do not silently carry local disk contents or virtio-pmem backing memory. TVMM now has an explicit `TVMT` storage-transfer stream for those objects: each object is identified by kind, machine disk index and exact byte count; nonzero extents come from host sparse-file evidence; zero coverage is explicit; writes are contiguous, bounded to one-megabyte frames and completed by per-object and stream finish records. A snapshot-backed adapter admits a disk or persistent-memory shape only when a `MigrationStoragePlan` accounts for exactly that shape. Treating backing bytes as if they had moved without that completed stream would create a different machine rather than migrate the original one.
        """#)

        DocText("Storage transfer order").docHeading(1).tocID("storage-transfer-order")

        DocText(#"""
        Storage migration is intentionally explicit composition rather than hidden copying. Admission still carries storage backing identity, sizes and placement in the opaque machine configuration, because those are machine-creation facts. After stop evidence makes the backing objects immutable, the source emits each object in canonical plan order. Host extent evidence determines data-versus-zero framing, but not correctness: the destination's completed coverage is exactly the object's byte count either way. Every accepted frame advances a small `(sequence, object ordinal, object offset)` frontier, so reconnect retransmission resumes at one exact byte position rather than scanning transfer history.
        """#)

        DocText(#"""
        The storage stream has its own TVMA stream label and shares the migration epoch and fresh authenticated channel. It is not memory, does not participate in dirty-page passes and cannot be transplanted into a memory or stopped-state position. Destination positions records advertise its exact frontier in a backwards-compatible extension: a storage-free machine keeps the original 32-byte positions payload, while a storage-bearing machine uses a 64-byte positions payload carrying sequence, object ordinal, object offset and finish evidence. The source uses that authenticated frontier to rewind uncertain emission after reconnect; the destination demultiplexes the storage stream into the same transfer session as memory and stopped state. Machine preparation is therefore a composition condition: RAM coverage, stopped-state finish and storage-stream finish must all be complete before the destination owns the stopped machine. Shared or replicated storage can satisfy that ownership condition without a byte copy, but only through the same explicit plan and completion evidence; omission remains failure rather than a convenient zero-length transfer.
        """#)

        DocText("Precopy convergence").docHeading(1).tocID("precopy-convergence")

        DocText(#"""
        Iterative precopy has one correctness hazard that is easy to miss in an embedder: host dirty logs are destructive. Once KVM or a native monitor returns a dirty chunk, the pages in that chunk no longer exist in the backend log even if the network pass later stops halfway. `MigrationPrecopyController` therefore owns a cumulative `MigrationDirtyBitmap` generation for one memory shape. Backend chunks may arrive at unaligned page indexes and in word-sized pieces; every accepted chunk is merged immediately, tail bits beyond the admitted memory shape are malformed evidence, and a failed log read never discards chunks already consumed.
        """#)

        DocText(#"""
        The generation is cleared only after the complete iterative pass carrying its exact words is accepted. A pass failure therefore retries the old pages plus any newly sampled dirt rather than either losing backend evidence or making the destination depend on transfer history. The embedder supplies the bounded policy: how many completed passes are allowed and the dirty-page count at which iteration may stop early. A zero-pass policy is meaningful and moves all post-image dirt into the stopped round. Reaching the pass limit is reported separately from convergence so the control plane cannot mistake a bounded choice for evidence that the guest stopped writing.
        """#)

        DocText(#"""
        This controller is deliberately not a machine orchestrator and does not hide transport backpressure. Its initial-copy and dirty-pass callbacks return true only when the transfer has accepted the complete operation; socket waiting, rate control, stopping vCPUs, storage immutability and final state capture remain machine composition. `HostMachineControl.driveMigrationPrecopy` closes the hosted precopy side of that boundary: it supplies the exact memory shape, translates destructive hypervisor dirty-log chunks from unaligned guest extents into memory-relative pages, activates or aligns logging once before the first initial-image attempt, reads one guest page at a time and drives a `MigrationNetworkSourceConnection`. It never discards a generation when an interrupted initial copy is resumed, because pages already copied may have been written again. The controller's cost is proportional to the bitmap words and dirty bits being processed, not to the number of completed migration passes.
        """#)

        DocText("Ownership order").docHeading(1).tocID("ownership-order")

        DocText(#"""
        After admission, precopy runs while the guest runs. Dirty passes are driven by the embedder's bounded convergence policy, normally through `MigrationPrecopyController`; bitmaps remain cumulative after an interrupted pass. Terminal stop emits the final dirty pages, exactly one memory-finish frame and then CPU and required-device records in canonical order. `HostMachineControl.stopAndCaptureMigration` composes that boundary on the KVM-hosted machine: it holds every vCPU stopped and settled, samples the final destructive hypervisor generation directly into the caller's cumulative bitmap, adds device-model writes, emits memory and stopped state through the threaded connection, and makes a successful capture terminal for the source machine. That terminal stop is local fencing evidence; a failed or cancelled capture resumes the guest with migration positions exact for retry or abort. Because the hypervisor has one destructive dirty-log stream, snapshots are refused while a migration attempt owns it; `endMigrationDirtyTracking` is the explicit abort edge after the control plane decides the attempt cannot be retried, and only a later full snapshot becomes a new baseline. Every emission is definite: transport acceptance advances the migration position, while pre-send backpressure consumes neither the migration sequence nor the confidential transport sequence.
        """#)

        DocText(#"""
        The destination does not run what it receives. It becomes prepared only after complete memory coverage, the finished stopped-state stream and, for a storage-bearing shape, the finished storage stream. Prepared proves installation; the source's commit record is emitted only when its checkpoint commits with source fencing and durable-decision evidence; destination acceptance of that authenticated commit is the atomic ownership move. A lost acknowledgement after commit is not an abort. Retirement waits for the destination's acknowledged durable decision.
        """#)

        DocText("Confidential network stream").docHeading(1).tocID("confidential-network-stream")

        DocText(#"""
        The confidential transport is carried by a real TCP byte stream in the hosted monitor. `MigrationNetworkListener` owns a listening socket and `MigrationNetworkStream` owns one accepted or outbound connection. They deliberately implement no migration framing, discovery, peer identity or key agreement: every plaintext record is already protected by TVMS before it reaches the socket, and every byte read from the socket is passed to the receiving confidential endpoint without interpretation. The endpoint rejects malformed fixed TVMS fields as soon as their bytes arrive, so hostile plaintext cannot remain harmless-looking buffered input merely because the sender stops before a complete header. This keeps the network thin enough that its only semantic contract is ordered reliable bytes, clean end-of-stream, exact partial-write reporting, exact nonblocking zero-progress evidence and readiness evidence for a host event loop. Descriptor ownership is exact under concurrency: socket operations pin the descriptor while they are inside the kernel, the first close excludes new operations and wakes pinned stream operations, and only then is the number closed. A listener's accept uses bounded internal polling so close can always retire it, while every accepted stream starts in the same blocking mode as an outbound connection regardless of the host kernel's listener flag inheritance. No POSIX descriptor reuse can therefore turn a racing migration read or write into I/O on an unrelated host object.
        """#)

        DocText(#"""
        Socket backpressure is not migration acceptance. A TCP write may consume a proper prefix of one ciphertext frame, while `protectWhenAccepted` must advance a confidential sequence only for a complete accepted ciphertext record. The correct composition is therefore output queue first: the endpoint emits complete ciphertext into `MigrationConfidentialOutputQueue`, the network writer drains exact prefixes as the socket accepts them, and migration sequence state never depends on whether the peer's kernel has acknowledged TCP bytes. A failing write or malformed input makes the connection ambiguous; the control plane replaces it with the next connection number, fresh directional keys and the authenticated migration positions rather than trying to resynchronise inside ciphertext.
        """#)

        DocText(#"""
        `MigrationNetworkSourceConnection` and `MigrationNetworkDestinationConnection` are the threaded hosted composition over that byte stream. Each owns one reader and one writer thread, serializes every endpoint mutation on the connection, and uses a bounded output queue whose minimum capacity is one maximum-size TVMS frame. Data emission reaches the queue through `protectWhenAccepted`, so a full queue remains exact pre-send backpressure. The nonblocking methods preserve that evidence for an embedder with its own scheduler; the blocking precopy methods use the connection writer as that scheduler and wait inside the output queue's whole-frame atomic accept, so cancellation, close or failure still consume no migration or TVMS sequence. `MigrationNetworkSourceConnection.drivePrecopy` composes those blocking operations with `MigrationPrecopyController`, leaving only the machine's dirty-log sampler and page reader to the host migration lane. Control emission is different because protecting a control record consumes a TVMS sequence immediately: construction and queue acceptance are one output-queue atomic operation under the endpoint lock, so close, writer failure or a competing data frame cannot intervene after the sequence has moved. The destination queues positions automatically when the connection is constructed and queues prepared when incoming authenticated data makes the transfer prepared; if output pressure delays that record, the writer's space-opened edge retries it without polling. On a replacement connection the source queues in the same automatic way the terminal record that already existed when that connection was constructed and whose arrival the accepted positions frontier still disproves. A terminal record first emitted on the same reliable connection is never requeued merely because older positions arrive behind it; positions on that connection are ordering evidence, not loss evidence. Both connection types can compose their endpoint's replacement connection onto an already connected replacement TCP stream while carrying migration positions forward and dropping old ciphertext with the old keys. Explicit commit, abort, abandonment, connection replacement timing and durability acknowledgement remain control-plane decisions because fencing, recovery policy and durable storage are outside the network.
        """#)

        DocText(#"""
        Listener addressing is host control-plane configuration. An ephemeral listener reports its actual numeric service through `localService`, which is how tests and a control plane publish the selected port without scanning or guessing. Peer authentication does not come from the socket or network address: it remains the attempt transcript, exporter secret and provisioned keys, so an arbitrary peer that can reach the listener still cannot produce valid migration plaintext. Close uses shutdown before descriptor close so a blocked reader or writer cannot remain pinned on a reused POSIX descriptor; public status separates clean input end, network failure, endpoint failure and output failure because replacement policy depends on that difference.
        """#)

        DocText("Evidence and remaining boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests pin the admission wire byte-for-byte, malformed and trailing-input refusal, compatibility decision order, single-answer machine binding, exact memory and stopped-state installation, legacy refusal of storage-bearing shapes when no storage plan is supplied, exact sparse disk and persistent-memory transfer, backpressure retransmission at the authenticated storage frontier, dirty-bitmap unaligned chunk merging, failure-retained cumulative generations, bounded convergence/pass-limit behavior and pass-history-independent cost, atomic receiver refusal, page-run splitting above the one-megabyte migration payload bound, storage-aware control positions in both canonical payload spellings, confidential endpoint demultiplexing, TCP byte-stream transmission without message-boundary assumptions, confidential record transport across a real loopback TCP connection in arbitrary receive chunks, close racing a blocked read or accept without descriptor reuse, a threaded complete migration over real TCP from initial positions through prepared, commit, durable acknowledgement and retirement, refusal of unauthenticated network plaintext without receiver effects, bounded output construction, exact resume across threaded output backpressure at multi-megabyte scale through controller-driven blocking precopy, replacement-connection ownership continuity and one complete confidential migration from admission through retirement. The tests use real migration receivers, authentication, encryption, sockets, reader/writer threads and sequence ownership rather than comparing transcripts alone.
        """#)

        DocText(#"""
        This is still the monitor's migration machinery, not a production cloud migration service. Tessera's host control plane must supply authenticated host identities, exporter secrets, durable decision storage, machine construction, replacement-connection policy and the host backing read/extent/write closures for the storage stream. Live guest evidence on physical machines remains separate conformance evidence, and storage immutability plus durable control-plane storage remain outside the memory/state capture primitive. What the implementation now closes locally is the previous gap between wire-level migration pieces, machine-shaped installation, a usable confidential network byte stream and its threaded endpoint scheduling, hosted dirty-log/precopy composition, terminal stopped-machine capture over the exact vCPU/device state surface, an exact storage-transfer composition for local disks and virtio-pmem and a reusable exact dirty-generation convergence controller rather than their previous blanket refusal or caller-side bitmap improvisation.
        """#)
    }
}
