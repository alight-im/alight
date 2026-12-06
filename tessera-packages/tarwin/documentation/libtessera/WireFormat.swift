import DocKit

/// Conceptual guide to LibTessera channel wire format version 1.
@DocPage(title: "LibTessera channel wire format", path: "tarwin/libtessera/wire-format")
enum LibTesseraWireFormatGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Channel messages are fixed-schema byte sequences. Version 1 is little-endian: a 24-byte header, then fixed fields at natural alignment, then variable-length values in schema order. A variable-length String, Bytes or Vector is a u64 element or byte count followed by its elements and zero padding to the next eight-byte boundary. Optional is a u64 presence word followed by the value when present. A handle is not an integer value in the body; it is a u32 index into the message's handle array, or `0xFFFF_FFFF` for none.
        """#)

        DocText(#"""
        `MessageEncoder` and `MessageDecoder` are deliberately small because every generated client and service depends on them. They do not allocate, they never copy the caller's input into hidden storage, and they treat malformed input as a data error rather than a trap. Encoding into a full caller buffer latches overflow; finishing then throws `bufferTooSmall` or the exact invalid-shape error the state represents. Decoding checks every access before performing it.
        """#)

        DocText("Canonical form").docHeading(1).tocID("canonical-form")

        DocText(#"""
        Canonical form is part of the wire contract, not a preferred style. Fixed-field and vector padding must be zero. A String must be valid UTF-8. Boolean values are exactly zero or one. An optional presence word is exactly zero or one. A handle index must either name a handle actually present in the handle array or be the canonical none value. Reserved bits in the header must be zero when the format defines them as reserved.
        """#)

        DocText(#"""
        These rules exist because channel messages cross trust and ISA boundaries. Accepting nonzero padding or a second spelling of the same logical value creates ambiguity at exactly the point where one endpoint may be generated code and the other handwritten service code. The decoder therefore refuses the non-canonical spelling instead of normalising it.
        """#)

        DocText("Counts and arithmetic").docHeading(1).tocID("counts-and-arithmetic")

        DocText(#"""
        Every byte count, element count, maximum and remaining-size comparison uses checked or width-aware arithmetic. A negative Swift count passed to `beginVector(count:)` is invalid input: the encoder latches overflow and `finish()` refuses the message rather than trapping or emitting a huge u64. A hostile u64 read from the wire is never converted directly into an allocation size or pointer arithmetic; it is first bounded by the bytes actually remaining and by the format maximum.
        """#)

        DocText(#"""
        The format maximum is 65,536 bytes and at most 64 handles. Those limits are deliberately independent of the larger buffers a caller may own: they let services use fixed-size records and give malformed-count rejection an exact ceiling. Larger application protocols must be split into objects or streams rather than stretching this message header.
        """#)

        DocText("Ordinals and transactions").docHeading(1).tocID("ordinals-and-transactions")

        DocText(#"""
        A method ordinal is FNV-1a 64 over the fully qualified `service/method` UTF-8 name. The ordinal names the schema; it is not a security capability and it is not dispatch authorization. The transaction identifier is supplied by the caller's `TransactionIds` generator. Request identifiers are odd in the current implementation so bit zero can continue to distinguish client-originated request traffic from event traffic in protocols that use that convention.
        """#)

        DocText(#"""
        `channelRequest` is the RIDL request-reply transport. It performs one blocking `Channel.call`, then requires the reply to be flagged as a response, not an event, with the same ordinal and transaction identifier as the stamped request. Error replies are converted to `TesseraError`. A reply that merely happens to arrive on the right channel is not accepted unless all of those identity facts agree.
        """#)

        DocText("Zero-copy views").docHeading(1).tocID("zero-copy-views")

        DocText(#"""
        `MessageDecoder` returns `UnsafeRawBufferPointer` views for bytes and strings. Those views borrow the message storage. They must never be stored beyond the message's lifetime, and mutation of the underlying message while a view is live is outside the API contract. This is the same ownership discipline as the kernel-facing records: fixed borrowing storage in exchange for no allocation and no hidden lifetime.
        """#)

        DocText(#"""
        Handle views borrow the caller's handle array in the same way. The encoder writes handles only into the array supplied at construction; its handle count is the exact number consumed. The decoder resolves indexes against the array supplied at construction, so moving a message without its handle array cannot accidentally reinterpret indexes as live object handles.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing-expectations")

        DocText(#"""
        A change to this file needs behavioral tests for both endpoints of every invariant: the valid canonical spelling is accepted, the non-canonical spelling is refused, no bytes outside the caller's buffer are written, and refusal is a typed error rather than a trap. Scale cases should exercise exact-boundary values, not only small examples. ISA parity matters because the format itself is architectural contract even when the host implementation is portable Swift.
        """#)
    }
}
