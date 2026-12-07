import DocKit

/// Conceptual guide to process startup and runtime information in LibTessera.
@DocPage(title: "LibTessera startup and runtime", path: "tarwin/libtessera/startup-runtime")
enum LibTesseraStartupRuntimeGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin has no environment-variable side channel and no inherited integer file-descriptor namespace. The facts a process starts with arrive in one authenticated Startup message on its bootstrap channel: identity, flags and a table that names each initial handle by tag. Runtime facts that can change later are read through shared kernel pages or explicit objects rather than through global mutable library state.
        """#)

        DocText("Startup message").docHeading(1).tocID("startup-message")

        DocText(#"""
        The Startup message begins with the `TSRT` magic and version, identity words and a fixed-size entry table. Each entry pairs a tag with an index into the message's received-handle array. `StartupMessage` requires the message length, entry count and handle count to agree exactly. Every received handle must be named once, so a duplicate index or an unnamed extra handle is malformed input rather than an implementation-defined alias.
        """#)

        DocText(#"""
        The strict one-to-one rule is a trust-boundary rule. Startup handles are capabilities with distinct meanings: the standard streams, the System channel and process/job authorities are not interchangeable even when two entries happen to reference similar object types. Accepting duplicates or extra handles would leave ownership ambiguous at the exact point where a process has not yet established any other recovery channel.
        """#)

        DocText(#"""
        `handle(tag:)` returns a borrowing copy of the handle value, but the handle itself is owned by the process like every other installed handle. Closing it remains the caller's explicit operation. There are no hidden duplicate counts in LibTessera and no implicit close when the parsed message storage goes away; parsing never owns the message bytes or the table entries.
        """#)

        DocText("Runtime startup composition").docHeading(1).tocID("runtime-startup-composition")

        DocText(#"""
        `runtimeStartup` is the allocation-free composition that a process runtime performs immediately after the architecture entry stub captures the bootstrap-channel argument. It reads the sole bootstrap message into caller-owned storage, validates the exact TSRT record, builds the direct `StartupTable`, copies the optional launch Memory and required entitlement Memory into caller-owned memory, and exposes both through strict borrowing views. The composition does not allocate, does not install hidden global state and does not take ownership of the caller's buffers; lifetimes remain explicit at the one point in process startup where no general allocator or runtime service may yet exist.
        """#)

        DocText(#"""
        `StartupTable` is authority decoding, not a display convenience. Duplicate startup tags are malformed because the table is a mapping and one entry would otherwise shadow another; zero handle values are malformed because handle zero is never a valid object name. Tags zero through 31 occupy direct fixed slots. A newer tag outside that range remains visible by scanning the original message rather than making an older runtime reject an otherwise valid startup, while duplicates are rejected for every tag value because they have no coherent meaning in any version.
        """#)

        DocText(#"""
        The composition exposes the System channel when it is present, but does not use its absence as a local policy refusal: early boot and kernel-test processes can exist before the operating-system service behind that channel. It rejects Presence in a process the launcher did not mark as main because Presence has no duplicate or transfer rights, so a child cannot legitimately possess a second startup copy. Presence is not demanded of every main process because a non-interactive service can be a main process without belonging to an interactive application session.
        """#)

        DocText("Launch information").docHeading(1).tocID("launch-information")

        DocText(#"""
        `launchInfoCreate` builds the Memory object a launcher passes to `Process.launch`. It writes the launch reason, launch arguments and optional document or URL into one bounded canonical encoding. The implementation uses fixed-size records and `memoryWrite` because the native library cannot allocate. Views returned by `processArguments` and `entitlementSet` borrow the backing memory and remain valid only while that memory remains mapped and unmodified.
        """#)

        DocText(#"""
        This object is input to process creation, not a mutable communications buffer. After launch submission its lifetime follows the asynchronous completion contract: it must remain valid until the completion for the launch arrives. Mutating it while the kernel or launcher may still read it is outside the ownership contract even if the bytes happen to be writable.
        """#)

        DocText("Runtime pages").docHeading(1).tocID("runtime-pages")

        DocText(#"""
        Time, entropy epoch, power and entitlement facts use shared pages where the kernel can publish a new fact without requiring a system call for every reader. Readers use sequence or generation discipline: read the version or sequence boundary, read the payload, then read the boundary again. A torn or changing publication is retried or treated according to the type's contract; it is never half-consumed as authoritative data.
        """#)

        DocText(#"""
        The random subsystem is the clearest example. Tarwin publishes a virtual-machine generation so LibTessera can reseed per-thread generators after snapshot restore. The fast path draws from the local generator without entering the kernel; the kernel is entered only when seed material or generation recovery requires it. Correctness is the freshness contract, not the number of system calls performed in a test.
        """#)

        DocText("Entitlements").docHeading(1).tocID("entitlements")

        DocText(#"""
        Entitlement pages are sorted for binary search, and replacement pages arrive through System `entitlementChanged` events. The memory-handle overload of `entitlementSet` copies such a replacement object into separate caller storage and indexes it as one complete `EntitlementSet`; a runtime swaps that value into its own state rather than mutating the old borrowing snapshot underneath existing readers. Searching a page is only discovery of whether a named entitlement is present. It is not a licence to pre-refuse an operation in the client: kernel and service policy can include job ceilings, object rights, resource ownership, audit requirements and time-varying state that the page alone cannot express.
        """#)

        DocText(#"""
        This distinction keeps authority in one place. LibTessera may use the page for diagnostics and service-selection facts, but operations still enter their authoritative object call. Policy failures returned from that call carry the subsystem, detail and audit information minted by the authority that made the decision.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing-expectations")

        DocText(#"""
        Startup and runtime parsing needs behavioral tests for exact shapes, canonical encodings, boundary-sized inputs and hostile counts. Tests should prove which storage is borrowed and which errors are typed refusals. They should not assert implementation constants that the format permits to evolve, and they should not confuse successful submission of process creation with successful creation of the child: the completion carries that separate result.
        """#)
    }
}
