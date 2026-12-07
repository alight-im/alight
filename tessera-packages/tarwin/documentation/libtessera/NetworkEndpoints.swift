import DocKit

/// Conceptual guide to LibTessera's endpoint transport surface on Tarwin.
@DocPage(title: "LibTessera network endpoints", path: "tarwin/libtessera/network-endpoints")
enum LibTesseraNetworkEndpointsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        An Endpoint is the kernel-level network object beneath every higher protocol stack. LibTessera exposes the endpoint itself, not a socket-like compatibility runtime: creation, binding, listening, synchronous option control, and completion-based accept, connect, send and receive operations. Name resolution, interface policy, proxies, TLS and application protocols live in services or libraries above this object surface.
        """#)

        DocText(#"""
        The library's responsibility is exact transport. It carries the caller's address, scatter list, flags, completion port and key in the kernel's word order, checks only shapes that can never succeed, and leaves entitlement, protocol state, address ownership, quota and reachability to the kernel network worker. Network client, server, local and raw authority are admission properties of the endpoint object, not facts user code can duplicate reliably.
        """#)

        DocText("Addresses and buffer lists").docHeading(1).tocID("addresses-and-buffers")

        DocText(#"""
        `NetAddress` is the fixed 32-byte wire record: family, port, flags, sixteen address bytes, scope and reserved space in little-endian form. IPv4 occupies the first four address bytes. A link-local IPv6 scope is meaningful only when the scope-valid flag is present. Because the record is wire memory rather than a host socket type, callers should construct and inspect it through the LibTessera surface rather than transmute platform socket structures.
        """#)

        DocText(#"""
        Send and receive operations take a list of 16-byte Buffer entries, each an address and a length. A synchronous entry can copy a fixed address record before returning, but asynchronous data memory remains caller-owned until the completion. That includes the buffer list itself, every byte range it names, datagram records in a batch, and the destination or source storage an operation writes. Empty lists and unknown flags are local shape failures; object type, object state and memory validity remain kernel judgments.
        """#)

        DocText("Flags are a contract, not payload").docHeading(1).tocID("flags")

        DocText(#"""
        Version-one endpoint creation defines `reuseAddress` and `dualStack`; sends define `push`, `more` and Tarwin's `transmitTime` extension; receives define `peek` and `waitAll`. Bits outside those masks are not forward-compatible extension payload. They are undefined input, and LibTessera refuses them before entering the kernel. A new train that assigns meaning to a bit can admit it deliberately; an older library must not silently launder it into a kernel request.
        """#)

        DocText(#"""
        The same rule applies through submission rings. The ring forms of endpoint send, receive, send-to, receive-from and batched datagram operations enforce the same masks as their system-call forms before publication. This keeps the two transports behaviorally identical: choosing the ring fast path changes where the operation is queued, never what the operation means.
        """#)

        DocText("Completion semantics").docHeading(1).tocID("completion-semantics")

        DocText(#"""
        Accept, connect, send and receive are registered when their call or ring submission succeeds and complete later on the requested port. For a stream, zero bytes received means orderly peer close. For datagrams, truncation is reported in completion or message flags rather than by silently resizing memory. A batch completes a count of whole datagrams; it never concatenates separate messages merely because the caller supplied one large buffer.
        """#)

        DocText(#"""
        Cancellation and timeout remain port operations. LibTessera does not fabricate a deadline inside connect or receive; a caller that needs one uses the port and key discipline already present in the object model. This separation keeps network operation state in one owner and prevents a convenience layer from hiding cancellation races.
        """#)

        DocText("Options").docHeading(1).tocID("options")

        DocText(#"""
        `EndpointOption` names every selector of the version-one contract, from `noDelay` through `ipV6Only`. Most values are exactly one little-endian u32. Multicast join and leave carry the address-plus-interface shape, and `bindToInterface` carries the interface-name bytes. LibTessera refuses a wrong-length buffer for a u32-shaped selector before entry, while variable-shape values are copied and judged by the kernel because their exact form is option-specific.
        """#)

        DocText(#"""
        `endpointGetOption` returns the byte count written. A short output buffer remains a kernel `bufferTooSmall` answer rather than a local pre-refusal, so callers can use the error detail to size their storage. Support is deliberately per selector and endpoint state: an unsupported option is an honest `unsupported` answer, not an emulation that only partially changes behavior.
        """#)

        DocText(#"""
        `endpointInfo` follows the same strict fixed-record rule as the other object topics. The endpoint family, protocol and lifecycle state are closed version-one enumerations; the top-level reserved word and each embedded address's reserved word must be zero, and undefined address flag bits are not payload. Zeroed local or peer addresses remain valid when the endpoint state has no such address. Anything else is kernel-contract corruption rather than a partially trustworthy endpoint snapshot.
        """#)

        DocText("Timed datagrams").docHeading(1).tocID("timed-datagrams")

        DocText(#"""
        Tarwin's pacing extension makes the first buffer of a timed datagram an eight-byte `TransmitTime` rather than payload. The packet leaves no earlier than that Monotonic instant. A timed send cannot also be corked with `more`, and each message in a timed batch must start with its own transmit-time buffer. These are local structural rules because the caller's memory already contains the facts needed to decide them.
        """#)

        DocText(#"""
        The library deliberately does not interpret the timestamp as a deadline or quality-of-service policy. Horizon admission, endpoint protocol, queue ownership and transmission scheduling belong to the kernel network composition. Removing the time buffer from payload and preserving exact ordering are transport semantics; deciding when the machine may send is network policy.
        """#)

        DocText("Evidence expectations").docHeading(1).tocID("evidence")

        DocText(#"""
        Behavioral tests should run through the production endpoint call decoder and network worker, not only inspect words in a mock. Meaningful cases include loopback TCP connect and orderly close, UDP datagram ordering and source addresses, batched datagram counts, timed transmission, option set/get round trips, local flag refusals that make no kernel entry, and ring submissions decoded by the kernel's own ring reader. Scale evidence must show that readiness and option lookup do not scan unrelated endpoints.
        """#)
    }
}
