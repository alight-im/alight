import DocKit

/// Conceptual guide to user trace-ring creation, mapping and association in LibTessera.
@DocPage(title: "LibTessera user trace rings", path: "tarwin/libtessera/trace-rings")
enum LibTesseraTraceRingsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        User tracing is zero-cost only when the pieces are separated correctly: category admission is a read of a shared bitmap, event publication is a write into the calling thread's ring, and neither operation enters the kernel. Kernel and service work belongs to setup and consumption, not to the hot path. LibTessera therefore composes tracing in three explicit stages: publish one enable bitmap for the process, create a separate ring Memory object when a thread is spawned, and give the trace service the pair that names which thread that ring belongs to.
        """#)

        DocText("Enable bitmap").docHeading(1).tocID("enable-bitmap")

        DocText(#"""
        `threadTraceEnableMapCreate` creates one machine page of fresh Memory and maps it read-only in the process. The first 4 KiB are LibTessera's fixed bitmap extent: 32,768 category bits. The process initializes every bitmap word to zero before reducing its own mapping to read-only, so every category starts disabled. The returned Memory handle is a reduced publication authority carrying exactly duplicate, transfer, read, write and map rights; it is the handle a process gives to the trace service. The service maps it writable and remains the only writer.
        """#)

        DocText(#"""
        Category names hash to bitmap bits, so collisions are expected. A collision may cause an event for a nearby category to be written even when nobody asked for that exact category. That is not a correctness failure: the record carries the category name and the trace service drops collisions while consuming. The bitmap only protects the hot path from the common case in which no recording is active.
        """#)

        DocText("Ring ownership").docHeading(1).tocID("ring-ownership")

        DocText(#"""
        A thread's ring is never part of its stack or TLS Memory object. `threadSpawnTraced` reserves contiguous address space for layout convenience, but creates a distinct Memory object for the ring and maps it after the thread's private area. Sharing the ring with a tracer therefore cannot expose one byte of stack, TLS templates, control data or library reclamation state.
        """#)

        DocText(#"""
        The spawning composition initializes the ring before the thread starts. It writes the `TUTR` header, zeroes every record slot and initializes the head, tail and dropped-event words. Initialization is deliberately separate from making a writer: the clock and bitmap belong to the running thread's runtime, while canonical initialization must happen before the service can receive the object.
        """#)

        DocText("Association").docHeading(1).tocID("association")

        DocText(#"""
        The bytes of a user-writable ring cannot authenticate their owner. `threadSpawnTraced` therefore returns `ThreadTraceAssociation`: the spawned thread's boot-unique kernel object identifier and a duplicate Memory handle for exactly that thread's ring. Tarwin thread handles deliberately cannot leave their process, so the service is given immutable identity rather than a thread capability. The pair is the evidence a process passes to the trace service through a service request that authenticates the sender; kernel or service state formed from that pair is authoritative. No thread-id field is added to the shared memory format, because the producing thread could write it.
        """#)

        DocText(#"""
        The association Memory handle is caller-owned. It carries duplicate, transfer, read, write and map rights and no object-management authority. It may be transferred to the tracer, duplicated for a supervisor or closed when tracing is not being attached. Closing it does not destroy the thread's ring while the thread's own mapping exists. This follows the same explicit ownership rule as every other LibTessera handle composition: there is no hidden reference count in the library.
        """#)

        DocText(#"""
        Threads that already exist use `threadTraceAdopt`. It creates, maps and initializes a ring for the calling thread and returns the same kind of association. This is how the initial thread participates: its thread control block is not necessarily part of LibTessera's spawning layout, so adoption returns the ring base directly instead of writing discovery state into memory it does not own.
        """#)

        DocText("Thread discovery and writing").docHeading(1).tocID("thread-discovery")

        DocText(#"""
        Spawning writes the ring base and enable-bitmap base into LibTessera's private `ThreadRecord`, reached through the control block's runtime-owned library-state word. The final two control-block words remain zero because TVISA reserves them and `Thread.create` rejects nonzero values. `threadTraceAddresses` follows that owned chain once when a thread starts. These addresses are not service-side proof; they are the thread's own discovery mechanism. The thread then constructs a `TraceEnableMap` over LibTessera's fixed 4 KiB bitmap and attaches a `ThreadTraceRing` at the ring base.
        """#)

        DocText(#"""
        Attaching never reinitializes the ring. The shared producer head is the durable publication position, so a runtime may construct the writer after thread startup without losing or repeating records. Once attached, `begin`, `end`, `instant`, `counter` and `flow` perform no kernel entry: a disabled category costs one bitmap load and an enabled event costs a clock read plus one fixed-size record write with release publication.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing-expectations")

        DocText(#"""
        Behavioral tests must prove three different contracts independently. The spawn composition must create a separate mapping, initialize canonical bytes before start, preserve the control block's zero reserved words and write the runtime-record discovery addresses. The attach operation must preserve the existing publication position and reject bytes that are not an initialized canonical ring. The service-facing association must be treated as ownership evidence, never as information parsed back out of writable user memory.
        """#)
    }
}
