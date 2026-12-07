import DocKit

/// Conceptual guide to the System channel client compositions.
@DocPage(title: "LibTessera System services", path: "tarwin/libtessera/system-services")
enum LibTesseraSystemServicesGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The System channel is the process's line to the operating system and the root of service discovery. It is not a magical bootstrap object with different ownership rules: it is an ordinary Channel endpoint carrying wire-format-v1 messages under the `tessera.system` ordinal namespace. LibTessera exposes both the canonical message encoders and small no-allocation compositions that run one blocking `Channel.call` and validate the exact reply schema.
        """#)

        DocText("Client compositions").docHeading(1).tocID("client-compositions")

        DocText(#"""
        `systemAttach`, `systemAckLifecycle`, `serviceConnect` and `serviceList` are convenience compositions, not additional kernel calls. Each writes a canonical request into caller-owned request storage, stamps a fresh transaction identifier through `TransactionIds`, performs a blocking channel call with the caller's deadline, matches ordinal and transaction identity, converts error replies to `TesseraError` and then validates the method-specific schema. The buffers remain caller-owned throughout; nothing is retained by LibTessera after return.
        """#)

        DocText(#"""
        Request buffers may be larger than the encoded request. The composition slices them to the exact encoded length before entering the kernel, so unused scratch bytes are not accidentally sent as trailing wire input. Response buffers are capacity only: the kernel writes the actual reply and the schema decoder sees the exact byte and handle counts the transport reports.
        """#)

        DocText("Exact replies").docHeading(1).tocID("exact-replies")

        DocText(#"""
        A successful reply is exact. `attach` and `ackLifecycle` have empty bodies. `connectService` carries exactly one handle and no trailing bytes. `listServices` is one complete vector of ServiceInfo records and no trailing bytes. The public fixed-record `serviceList` composition turns that vector into the 160-byte records LibTessera exposes to applications. Bytes that merely look like canonical zero padding after the schema are still trailing input and are refused. This strictness keeps a broker or service bug visible at the protocol boundary instead of silently changing the shape a future client may depend on.
        """#)

        DocText(#"""
        Error replies deliberately do not use the success schema. A `connectService` error carries no service handle; the transport's error decoding runs before the one-handle success rule so the caller receives `NotFound`, `NotEntitled` or the broker's actual error rather than a misleading malformed-message error.
        """#)

        DocText("Ownership and malformed brokers").docHeading(1).tocID("ownership")

        DocText(#"""
        Handles in a reply have already moved to the caller when user code inspects the message. If a malformed `connectService` reply moves more than the single handle the schema permits, the high-level composition closes the surplus handles before refusing the reply. The first handle is not closed because it is the value the schema would have returned; when the whole reply is invalid the caller still owns it and can inspect or close it through the original response-handle storage. Valid services never depend on this recovery path.
        """#)

        DocText(#"""
        Names returned by `listServices` are borrowing UTF-8 byte views into the response buffer. They are not copied and they are not null-terminated strings. Copy them into caller-owned storage if they must survive reuse of the response buffer. The required-entitlement name is a fact for admission UI and diagnostics; it never authorizes the caller by itself.
        """#)

        DocText("Events").docHeading(1).tocID("events")

        DocText(#"""
        Events are messages with the EVENT flag and transaction zero. `SystemEvent` decodes known ordinals into typed cases and preserves unknown ordinals as `.unknown` so a newer system can add events without breaking an older client. Known events use exact schemas in handles as well as bytes: `grantDelivered` and `entitlementChanged` carry exactly one handle, while every other known event carries none. Surplus capabilities are malformed transport input, never inert metadata a client may ignore. Opaque pass-through events, such as network summaries, keep their raw body because LibTessera does not own that service-specific layout.
        """#)

        DocText(#"""
        `systemReadEvent` is the ownership-safe receive composition. It performs one `channelRead` into caller storage, slices both buffers to the exact counts received and then runs the strict event decoder. If validation refuses the message after its handles have already entered the process, the composition closes every one of those handles before rethrowing; malformed input cannot become a capability leak. A valid unknown event is still reported because protocols grow by ordinal. Its delivery includes the received handle count so the caller can close or deliberately interpret the entries in its original handle storage, but an older client must not guess their object types or rights.
        """#)

        DocText(#"""
        Lifecycle acknowledgement is part of process lifecycle cooperation, not an optional performance hint. When a lifecycle event carries `needsAck`, the process should acknowledge that sequence promptly after reaching a state in which the requested transition is safe. The acknowledgement call reports only the transport and reply truth; it does not prove the system has finished suspending or terminating anything else.
        """#)

        DocText("Authority boundary").docHeading(1).tocID("authority-boundary")

        DocText(#"""
        LibTessera validates local wire shape and ownership facts. It does not decide whether a service exists, whether the process is entitled to connect, whether a grant should be displayed or whether lifecycle admission is appropriate. Those decisions belong to the broker and the kernel objects behind it. This separation is why malformed input is refused locally while policy errors are preserved and returned exactly rather than pre-computed in the client.
        """#)
    }
}
