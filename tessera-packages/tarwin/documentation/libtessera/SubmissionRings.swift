import DocKit

/// Conceptual guide to asynchronous operations submitted through port rings.
@DocPage(title: "LibTessera submission rings", path: "tarwin/libtessera/submission-rings")
enum LibTesseraSubmissionRingsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A ring-backed port has two memory protocols. Its completion ring carries results out of the kernel; its submission ring carries operations in. Writing a submission is not a system call. It is the publication of one fixed-size record in memory the kernel already owns a description of. The operation starts only when the kernel consumes that record during a port turn, either because another thread is already inside the port or because the submitter later enters it.
        """#)

        DocText(#"""
        This distinction is the performance contract of section 10.5. A producer can queue namespace operations, file I/O, timers, waits, channel traffic, process launches, grant and picker interactions, stream control, power transitions and service work without paying one trap per operation. The cost of a trap is paid only when a thread must sleep, when the kernel has asked to be entered, or when the caller deliberately flushes the ring. Correctness never depends on flushing eagerly: an unflushed record is still ordered in the ring and is not lost.
        """#)

        DocText("Record shape").docHeading(1).tocID("record-shape")

        DocText(#"""
        Namespace-one submissions carry an asynchronous system call by its train call number. The operands are the system call's operands in order, with the trailing completion-port handle and key removed. Those two facts are redundant in the ring form: the completion port is the ring's own port and the key is the submission record's key lane. The first operand occupies the object lane and the next four occupy argument lanes. When more than five operands remain, the first four stay in the record and the rest live in an Appendix A.3 argument tail whose address occupies the last lane.
        """#)

        DocText(#"""
        The exact transformation matters. `File.readMemory` has seven system-call operands including its port and key, so five remain and the whole operation fits in one record; it does not use a tail. `Stream.control` has eight including its port and key, so six remain: stream, request, input address and input length fit the record, while output address and output length are the first two tail words. Dropping or shifting one of these words is not a small encoding error; it makes the kernel operate on the wrong memory or the wrong length.
        """#)

        DocText("Storage lifetime").docHeading(1).tocID("storage-lifetime")

        DocText(#"""
        A synchronous system call can encode a small record on its stack because the kernel copies the record before the call returns. A ring submission has no such copy point in user code. Every address written into a submission names storage whose lifetime extends to the completion: scatter lists, datagrams, channel blocks, input and output buffers, argument tails and canonical namespace or stream records. Reusing or mutating that storage early is data corruption the library cannot detect later.
        """#)

        DocText(#"""
        Ring methods that need a stream descriptor, stream packet, launch record, picker request or interaction token take caller-owned storage explicitly. LibTessera encodes the canonical little-endian bytes immediately before publishing the submission, and the caller keeps that storage valid and unchanged until the operation completes. The same rule applies to the tail memory used by `nodeCreate`, `nodeRename`, `streamControl`, `grantRequest` or `authorizationRequest`; LibTessera fills its first words before publishing the record, but deliberately does not allocate or hide that memory because allocation is outside the module's Embedded Swift contract. Bytes that the canonical record merely names, such as a launch name or picker title, and handles that the operation will move when consumed obey the same lifetime rule.
        """#)

        DocText("Local validation and kernel authority").docHeading(1).tocID("authority")

        DocText(#"""
        LibTessera refuses only shapes that can never be meaningful: empty scatter lists, a file cloned onto itself, undefined or mutually exclusive wire flag bits, an open mode with no data effect, reserved rights bits, malformed channel sizes, a misaligned wire record or a call number that cannot fit the ring namespace. The ring and system-call forms share the same validators, so transport selection never changes what spellings exist. Rights admitted by the bit mask, object type, object lifetime, entitlement admission, quota, device state and namespace policy remain kernel or service decisions. The ring record is therefore the transport of a request, not a proof that the request will succeed.
        """#)

        DocText(#"""
        A refusal delivered later is not exceptional transport state. It is the operation's completion, with the same error identity the system call would have returned. Cancellation follows the port's normal key and handle lifetime rules. The caller must not use success of the write operation as evidence that the I/O itself succeeded; only the completion carries that fact.
        """#)

        DocText("Consumption and backpressure").docHeading(1).tocID("backpressure")

        DocText(#"""
        `SubmissionRing` reports whether the kernel asked for notification when a record was published. A true answer means the kernel's reader had gone idle and the caller must enter the port for the record to be consumed. A false answer does not mean the operation completed, only that a live or pending reader will observe it without an extra wake. `shouldWait` is definite backpressure from a full ring: the correct response is to consume completions or flush, not to overwrite the record.
        """#)

        DocText(#"""
        `portFlush` is the explicit non-sleeping consumption edge. It enters with a polling deadline and treats timeout after consumption as success because the purpose was submission drain, not completion production. This preserves a narrow user surface while leaving sleep and cancellation semantics to the ordinary port calls.
        """#)

        DocText("Evidence expectations").docHeading(1).tocID("evidence")

        DocText(#"""
        Ring tests must decode submissions through the kernel's own `PortSubmissions` and `CorePortRingWork`, not only inspect bytes written by the producer. Behavioral coverage includes operand order, key preservation, completion delivery, local refusals that write nothing, full-ring backpressure, canonical launch and picker storage, and exact tail contents for wide namespace, stream, grant and authorization calls. Scale coverage matters because ring indices wrap and because operation cost must stay independent of the number of unrelated calls registered in a backend. Host decoder evidence is still host evidence: it does not claim a kernel composition has linked a file, endpoint, stream, launch or presence backend into production ring turns.
        """#)
    }
}
