import DocKit

/// Conceptual guide to user-space service transports.
@DocPage(title: "LibTessera service transports", path: "tarwin/libtessera/service-transports")
enum LibTesseraServiceTransportsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A synchronous service on Tarwin is built from two separable pieces. The service implementation owns ordinals, schemas and the objects behind them; the transport owns the exact channel operations that move a request, its reply and any handles. `LibTesseraServiceTransport` is the user-space transport half. It adapts LibTessera's typed channel calls to the production `ServiceLoop`, `ServiceClient`, `ServiceEventWriter` and `ServiceEventReader` implementations rather than defining a second service protocol.
        """#)

        DocText("Why the adapters are separate").docHeading(1).tocID("separate-adapters")

        DocText(#"""
        `LibTesseraNative` remains the small allocation-free core every program links: one typed method per kernel call plus the no-trap shared-memory machinery. A command-line tool or driver that never implements a synchronous service should not have to link boot-service composition merely because it uses channels. The service adapters therefore live in their own library product. A service links that product when it deliberately runs the production service loop or event writer.
        """#)

        DocText(#"""
        The dependency direction matters. LibTessera does not implement a parallel loop, duplicate header validation or invent a user-space client or event shape. `TarwinIPCServices` owns those wire invariants once, for kernel boot services and user services alike. The adapters supply only the operations that are necessarily transport-specific: server receive, the fused reply-and-receive, the client's blocking `Channel.call`, closing capabilities of undispatched malformed input, and the one-way event write and dedicated-event-channel read.
        """#)

        DocText("The fused service loop").docHeading(1).tocID("fused-loop")

        DocText(#"""
        `LibTesseraServiceChannel` implements `ServiceLoopChannel`. Its first operation is `Service.receive` into caller-pinned byte and handle storage. After the service handler has produced an answer, the steady state is not a separate reply followed by another receive syscall. It is the waiting form of `Service.reply`: one kernel entry accepts the response, switches back to the caller and leaves the server thread parked for the next request. When a caller is already waiting, the same kernel operation can complete as the next receive without the server running in between.
        """#)

        DocText(#"""
        The adapter preserves the three edges exactly. A fused next request is returned with the transport's transaction and byte and handle counts. A reply accepted without a next request is only `.replied`; the loop then performs its ordinary fallback receive. Failure before the reply is accepted is `.failed`, because repeating the reply would violate exactly-once service behavior. Once the kernel has accepted a reply, an error of the following wait never means the reply failed.
        """#)

        DocText("The blocking client").docHeading(1).tocID("blocking-client")

        DocText(#"""
        `LibTesseraClientChannel` implements `ServiceClientChannel` with the blocking form of `Channel.call`. The transaction is deliberately minted inside LibTessera immediately before the kernel entry: the generic client runtime writes zero as scratch, never a second transaction source. Its ordinal, version, protocol flags, canonical final padding and reply-identity validation remain in `ServiceClient`, while the adapter reports only transport evidence: response byte and handle counts, or the structured failure of a call that produced no response.
        """#)

        DocText(#"""
        A service error is not hidden as a transport failure. When the channel returns a well-formed error reply as response bytes, the production client runtime decodes the exact error body and exposes it as service evidence. Handles attached to malformed or identity-mismatched replies still belong to the receiving process, so the runtime calls `closeUndispatchedResponseHandles`; dropping them silently would leak capabilities just as surely as dispatching them would corrupt ownership.
        """#)

        DocText("Fixed handle conversion").docHeading(1).tocID("fixed-handle-conversion")

        DocText(#"""
        The generic service machinery speaks in raw `UInt64` handle words because it is independent of any user library. LibTessera speaks in typed `Handle` values. The adapter converts between the two in fixed inline scratch sized for the channel limit of 64 handles. Conversion is proportional to the handles actually carried by the message and never allocates, regardless of whether a message carries none or the maximum.
        """#)

        DocText(#"""
        This conversion does not weaken ownership. Handles received with a request have already moved to the service. Handles placed in a reply are moved by the channel operation itself; the adapter neither duplicates them nor closes them around the syscall. If a malformed undispatched message reaches the loop, `closeUndispatchedHandles` closes each delivered capability independently. Continuing after one close failure is deliberate: one bad name must not strand every later capability the kernel did deliver.
        """#)

        DocText("Events").docHeading(1).tocID("events")

        DocText(#"""
        `LibTesseraEventChannel` implements `ServiceEventChannel` as one direct `Channel.write`. `ServiceEventWriter` owns the canonical event header, zero final padding and malformed-encoder refusal. The adapter sees only an already framed message and its handle words. It returns whether the transport accepted the write; after the write is entered, success and failure ownership are exactly the ordinary channel-write contract.
        """#)

        DocText(#"""
        Events are one-way messages, not replies with a missing waiter. Their transaction is zero and the EVENT flag is set. Services must therefore publish them through the event writer rather than reusing a response encoder with the transaction cleared. Keeping this distinction in one production writer prevents a service bug from becoming a second wire dialect.
        """#)

        DocText(#"""
        `LibTesseraEventReadChannel` is the matching receiver for a dedicated one-way event endpoint. A nonblocking `Channel.read` that finds no message is `.empty`; a message is passed to `ServiceEventReader` as untrusted transport evidence, and the reader proves transaction zero, the EVENT shape, block alignment and dispatch ownership before generated decoding may consume it. Handles of malformed, unknown or rejected events are closed rather than becoming accidental client state. If a process multiplexes events with replies or ordinary input on one channel, a channel pump that owns that routing must implement the reading protocol instead; the direct LibTessera adapter deliberately does not pretend dedicated input is a demultiplexer.
        """#)

        DocText("Buffers and lifetimes").docHeading(1).tocID("buffers-and-lifetimes")

        DocText(#"""
        Both transports borrow their message and handle buffers only for the operation in progress. In the fused loop the same byte storage is intentionally both reply and next-request storage, and the same handle storage is both reply-handle list and next-request list. A handler must read every request field it needs before writing response bytes into that shared storage. This is not an accidental aliasing hazard; it is the memory contract that lets a server operate in fixed storage with no copies through an intermediate queue.
        """#)

        DocText(#"""
        The endpoint handle itself remains ordinary caller-owned object state. Constructing a transport does not duplicate the handle and destroying the transport does not close it. Service shutdown is therefore explicit object lifecycle policy: close the client-facing or server-facing endpoint when the service should end, or keep it open when the loop is merely being replaced.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocText(#"""
        `ServiceTransportTests` runs the adapters through the kernel's real channel pool, service call context and scheduler-backed direct-switch machine on all three system-call argument conventions. The loop test carries a capability in both directions across two requests and distinguishes the fused receive edge from the final fallback receive after peer close. The client test runs `ServiceClient` against that production loop with a capability moving in each direction and exact canonical body padding. One event test reads a publication through the kernel channel and validates it with the production event parser; the other composes the production writer and reader through both LibTessera adapters and closes the delivered capability exactly once. The benchmark measures empty and maximum 64-handle conversion shapes with an immediate gate, so the numbers isolate adapter cost rather than scheduler or wire latency.
        """#)
    }
}
