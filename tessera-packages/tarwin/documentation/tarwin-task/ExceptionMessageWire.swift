import DocKit

/// Conceptual documentation for the canonical exception message wire encoding.
@DocPage(title: "Exception message wire contract", path: "tarwin/task/exception-message-wire")
enum ExceptionMessageWireGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 11.4 delivers synchronous faults as exception messages to the thread's exception channel, then the process's, then each ancestor job's, then the system crash handler. Inside the kernel the routing walk lends pinned trap storage to those lanes, but a lane is a channel endpoint whose owner lives in another process. The bytes that cross the channel are therefore a contract, not an implementation detail: `ExceptionMessageWire` is the canonical version-one encoding of the complete message — the TIR runtime code, the faulting address, the registers and the frame-pointer backtrace the specification names as message content.
        """#)

        DocText("One register authority").docHeading(1).tocID("one-register-authority")

        DocText(#"""
        The message does not restate a register order. After its fixed 32-byte header it embeds one exact `ExceptionRegisterSnapshotWire` record, which carries its own magic, version, ISA byte and canonical word count. A reader learns the snapshot's extent from that header alone, so the message stays exact on every architecture without a second per-ISA layout table in the envelope, and the encoding can never disagree with the diagnostic register authority crash consumers already parse. Extending the register contract and extending the message envelope remain independent versioned decisions.
        """#)

        DocText("Exact runtime-code evidence").docHeading(1).tocID("exact-runtime-code-evidence")

        DocText(#"""
        The specification says a message carries the TIR runtime code when the fault maps to one. The wire makes that an exact consistency rule rather than a hint. Kinds with a fixed code — forward-edge integrity, return-address integrity, the stack protector, guard-page stack overflow, tag-check faults and shadow-stack faults — restate their canonical code exactly. A trap-site-table fault carries its nonzero table code. Every other kind carries zero. A message whose code field disagrees with its kind is malformed evidence and is refused before any value exists, because a crash consumer must never have to guess which of two authorities to believe.
        """#)

        DocText("Fixed-cost bound").docHeading(1).tocID("fixed-cost-bound")

        DocText(#"""
        Kernel evidence on a hot fault path cannot be variably expensive, so the wire bounds one message by construction: the header, at most forty register words and at most 64 backtrace frames — 896 bytes in total on every ISA. Capture itself stays caller-bounded at the frame-pointer walk; the wire bound is what lets a lane's serialization be sized once. Sixty-four frames is deep enough that the capture's own truncation terminator is the honest evidence a consumer needs when a chain runs longer, rather than a silently shortened prefix pretending to be the whole chain.
        """#)

        DocText("Write-nothing refusal").docHeading(1).tocID("write-nothing-refusal")

        DocText(#"""
        Validation is total before byte one is written in either direction. Writing proves the output holds the complete message, the frame count fits the wire bound and the runtime code is the kind's exact evidence; a refused write leaves the output untouched. Parsing proves magic, version, reserved-zero bytes, the closed kind domain, runtime-code consistency, the embedded snapshot's own canonical validation and an exact total length consistent with both the snapshot header and the declared frame count, with overflow in any length arithmetic treated as malformed input rather than a wrapped accept. A prefix of exception evidence is not an exception message, on the channel exactly as in the register codec the envelope composes.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        The codec owns byte order, field placement and validation only. Trap dispatch still owns machine-frame pinning and fault classification, the frame-pointer capture owner decides how deep a chain can be proved, the memory owner supplies fault-safe reads, and the IPC owner decides when an exception offer is serialized onto a lane. `ExceptionMessage.writeWire` is the narrow composition edge: it copies the borrowed register payload into the canonical snapshot of the proven ISA before byte one is written, so wrong-shape machine evidence is refused as malformed rather than serialized as a truncated register set.
        """#)
    }
}
