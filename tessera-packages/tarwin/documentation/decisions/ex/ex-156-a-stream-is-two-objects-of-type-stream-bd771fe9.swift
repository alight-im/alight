import DocKit

/// DocKit conversion of `EX-156` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-156 — A stream is two objects of type Stream over one record: the client end, which…", path: "tarwin/decisions/ex/ex-156-a-stream-is-two-objects-of-type-stream-bd771fe9")
enum DecisionEX156AStreamIsTwoObjectsOfBD771FE9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A stream is two objects of type `Stream` over one record: the client end, which LibTessera's `Stream` calls act on, and the device end, held by the service or driver that produces or consumes the data. `KernelStreamSpace` (`tarwin-syscall/streams`, `TarwinStreamKernel`) keeps them in a caller-pinned pool, an end found from its header's address; `KernelStreamContext` meets `StreamContext` over the native call context. A handle to one end carries none of the other's authority: a client call on a device end, or the reverse, is `AccessDenied`. Both ends are created with Duplicate, Transfer, Read, Write, Wait, Inspect and Manage. The device end's calls are a private bank of `extensions.txt` at 0x10300: `Stream.create(descriptor, buffers)`, `Stream.next(stream, out)`, `Stream.complete(stream, index, packet, status)`, `Stream.lost(stream, count, flags)` and `Stream.configure(stream, descriptor, buffers, status)`. `Stream.create` needs no entitlement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 31 says a Stream is a kernel-mediated ring "between the service or driver producing the stream and the client, with rights and OVERRUN signaling enforced by the kernel", and LibTessera section 16 defines only the client's calls. The producer needs an object of its own to act on, and giving it the client's handle would let a client complete its own buffers. Like a channel, a stream grants nothing by existing: what it reaches is decided by who is handed the client end, and section 25.4 leaves the class entitlements to the service that brokers the device.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 946, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
