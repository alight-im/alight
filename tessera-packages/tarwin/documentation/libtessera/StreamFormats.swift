import DocKit

/// Conceptual guide to stream descriptors and class-specific stream formats.
@DocPage(title: "LibTessera stream formats", path: "tarwin/libtessera/stream-formats")
enum LibTesseraStreamFormatsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A device stream begins as a 96-byte `StreamDescriptor`: class, device identity, requested ring geometry, stream flags and a 64-byte format area. The descriptor is not a capability proof and it is not the ring itself. It is the question a client asks the device producer. The producer answers with a stream handle and the ring geometry it actually negotiated, or refuses the format its hardware cannot provide.
        """#)

        DocText(#"""
        This negotiation boundary explains a distinction that is easy to miss. In `Stream.open` and `Stream.reconfigure`, a zero `bufferSize` is meaningful: it asks the producer to compute the smallest buffer that fits the format. In the train-private device-end `Stream.create`, zero is impossible because that call constructs the actual ring over existing Memory objects. LibTessera therefore validates the two shapes differently instead of treating every zero size alike.
        """#)

        DocText("Ring shape").docHeading(1).tocID("ring-shape")

        DocText(#"""
        Every stream ring has from two through 32 slots. One slot cannot implement the ownership exchange because the client and device would have no independent empty and full positions, and more than 32 cannot fit the kernel's fixed stream record. A caller-side count outside that range is refused before a system call. A requested buffer size above the fixed 64 MiB stream ceiling is likewise impossible locally, but it is a range failure rather than malformed input because the size itself is numeric negotiation state. Reserved flag bits are not transmitted as hopeful extensions: this train defines low-latency, wake-up and exclusive, and no other bits.
        """#)

        DocText(#"""
        The format bytes are deliberately not interpreted by the transport. The kernel treats them as opaque negotiation state because only the class-specific producer knows which rates, pixel encodings or sensor batching limits are real. LibTessera's typed views make the canonical layouts convenient and auditable, while `StreamFormat.rawWords` remains the narrow escape hatch for a class-specific extension explicitly negotiated with a producer.
        """#)

        DocText("The packed format record").docHeading(1).tocID("format-record")

        DocText(#"""
        The 64-byte format area is one packed record, not a union whose layout restarts at byte zero. Audio uses bytes 0 through 23 for sample rate, channel count, sample encoding, frames per buffer and a 64-bit channel mask. Camera uses bytes 24 through 47 for pixel format, dimensions, a Q16 frame rate, color space and HDR mode. Byte 48 is the rate shared by sensor and haptic streams, bytes 52 and 54 are their 16-bit sample-layout and pattern encodings, and bytes 56 through 63 are the sensor's maximum report latency in nanoseconds.
        """#)

        DocText(#"""
        The typed constructors write a complete zeroed 64-byte image before filling their class's fields. Because zero is the first defined value of every unused enumerant field, that image is canonical for this train. The typed projections decode only their class's facts but first validate every enumerant field in the fixed record, as the LibTessera descriptor reader does. An unknown enumerant therefore produces nil rather than being silently masked out; scalar capability values are still the producer's to accept or refuse.
        """#)

        DocText("Negotiation and reconfiguration").docHeading(1).tocID("negotiation")

        DocText(#"""
        A successful open completion carries three facts: the stream handle, the negotiated buffer size and the negotiated buffer count. The requested values are therefore inputs, not object state the client may assume. Reconfiguration uses the same descriptor shape while the stream is stopped. The device end receives the request as an event and answers either with a newly created ring or with a refusal; until that answer, the client cannot treat the old ring as reusable for the new format.
        """#)

        DocText(#"""
        A device may adjust size or count within its advertised constraints. It may not silently change the meaning of the packed format record: the class layouts are architecture contract. If a future train needs a new format fact, the correct evolution is a defined addition to that contract or a new control operation, not accidental reuse of another class's bytes by one driver.
        """#)

        DocText(#"""
        `streamInfo` is deliberately narrower than `StreamState`'s raw-representable transport value. Completion payloads may evolve additively, but the version-one object record has only configured, running, stopped and error. The typed object-info reader therefore rejects any other state as `BadState` instead of manufacturing an unknown lifecycle state that callers might compare accidentally.
        """#)

        DocText("Evidence expectations").docHeading(1).tocID("evidence")

        DocText(#"""
        Tests for this surface must inspect the bytes the kernel or device end actually decoded, not only construct Swift values. They must prove that zero requested size reaches `Stream.open`, impossible ring counts and unknown flags do not enter the kernel, every typed class projection round-trips at its specified packed offsets, projections can coexist in one record without mistaking another class's bytes for reserved padding, and non-canonical enumerants are rejected by the typed decoder. Stream creation and reconfiguration benchmarks cover both two-slot and 32-slot rings because ring width is the scale axis of the fixed kernel record.
        """#)
    }
}
