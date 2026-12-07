import DocKit

/// Conceptual documentation for `Log.kernelText` on Tarwin.
@DocPage(title: "Kernel log text", path: "tarwin/libtessera/kernel-log-text")
enum LibTesseraKernelLogTextGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `Log.kernelText` is a service-facing read of the machine's kernel log. On Tarwin it is deliberately not another system call: the kernel already publishes the log through the canonical shared ring of Tarwin section 28.1, and possession of that ring Memory object is the authority boundary. LibTessera's `KernelLogTextReader` composes the section 20.1 text operation over that mapping without entering the kernel and without consuming the log.
        """#)

        DocText("Non-destructive reading").docHeading(1).tocID("non-destructive-reading")

        DocText(#"""
        The ring has two different readers with two different ownership rules. The logger service's drain consumes entries: validation, delivery and only then tail release. `KernelLogTextReader` is the diagnostic snapshot reader. It never advances the consumer tail, so a request for text cannot destroy entries the logger has not drained and cannot alter the evidence a panic collector later reads. Its input is the mapped ring, not a copied snapshot owned by LibTessera; the service keeps the Memory object and mapping alive for exactly as long as the reader exists.
        """#)

        DocText(#"""
        Shared-memory publication is still treated as evidence rather than truth. Every fixed record is copied and validated through the canonical kernel parser before it is printable. Reserved bytes, enumerants, payload lengths and payload padding must be canonical. A malformed ring is `badState`; it is not partially rendered as if its undamaged prefix were authoritative.
        """#)

        DocText("Newest bytes, complete last line").docHeading(1).tocID("newest-bytes")

        DocText(#"""
        The contract asks for the newest `limit` bytes, ending with the log's last line. Records are rendered oldest to newest in the dmesg form `<level>[seconds] text`, with the integral seconds field at least five columns wide and a six-digit microsecond fraction. The output always ends at the newline of the newest complete line. When all retained lines do not fill the request the first line is complete too; when they do, the answer is exactly the byte suffix and may begin part-way through the oldest included line.
        """#)

        DocText(#"""
        This is a byte-window rule rather than a record-count rule. A caller can ask for a small tail of a machine that has been running for years without paying for the machine's history. The reader walks backwards only until enough newest lines cover the requested window, then formats just those lines forwards. Work is bounded by the requested byte count and the maximum line size, never by ring capacity, boot uptime or the number of overwritten records.
        """#)

        DocText("Publication races").docHeading(1).tocID("publication-races")

        DocText(#"""
        A head-only change does not invalidate a snapshot: entries before the old head were already published. Slot reuse is the dangerous race. In an attended ring the kernel cannot overwrite records the service has not consumed; in an unattended ring it publishes the consumer-tail movement before reusing a slot. The reader therefore retries the whole snapshot when the tail moves while it copies. The retry is bounded, after which the caller receives `shouldWait` rather than a possibly torn mixture of old and new payloads.
        """#)

        DocText(#"""
        Geometry failures write nothing: a zero limit is invalid and a short output is `bufferTooSmall` with the requested byte count in detail. Errors after validation zero the requested output prefix, so a caller cannot accidentally display a partially written or stale mixture as a kernel log.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The behavioral tests write entries through the production `KernelLog` ring writer and read them back through the LibTessera composition. They cover exact formatting, exact suffix behavior, newest-only history after twenty thousand unattended writes, malformed shared evidence, output geometry and the fact that no kernel entry or consumer-tail movement occurs. The scale benchmark measures 256-byte and 4,096-byte reads after twenty thousand records of history. This is host parity evidence for the shared-ring and user-side composition; it is not a claim that a booted kernel image has yet wired the logger service end to end.
        """#)
    }
}
