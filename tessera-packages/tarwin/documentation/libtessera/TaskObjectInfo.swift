import DocKit

/// Conceptual guide to task object information in LibTessera.
@DocPage(title: "LibTessera task object information", path: "tarwin/libtessera/task-object-info")
enum LibTesseraTaskObjectInfoGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Job, process and thread information is read through the same `Object.info` capability boundary as every other object-specific topic. LibTessera's `jobInfo`, `processInfo` and `threadInfo` methods are typed conveniences over that generic call: they select the topic equal to the object type, ask for version 1, require the complete fixed record and decode the exact little-endian layout. They do not add a second query channel, a cached snapshot or a privilege bypass.
        """#)

        DocText("Authority and consistency").docHeading(1).tocID("authority-and-consistency")

        DocText(#"""
        The kernel's task space is the authority for these records. It knows which object kind a handle names, whether the handle carries Inspect, which job-tree or process lock makes the record one consistent snapshot, and which scheduler or memory owner supplies CPU and footprint accounting. LibTessera cannot infer any of that state locally. Even when a caller already knows an object's identifier, the typed query still enters the kernel because the answer is live state rather than immutable identity.
        """#)

        DocText(#"""
        A record is a snapshot, not a sequence of independent reads. Process identity, lifecycle state, exit information and live thread and handle counts are assembled under the process's lock. Job population, child count, lifecycle state and memory accounting are assembled under the job-tree lock. A thread record is guarded by the lock of the process that owns the thread. Figures maintained outside the task space are supplied once by the machine boundary and then copied into the same fixed kernel scratch record before any user-memory copy is attempted.
        """#)

        DocText(#"""
        This ordering matters because the copy to user memory can fault or be preempted. Kernel locks are not held across that copy. A caller therefore receives one internally consistent record, but no atomic relationship between two separate calls: a thread may run, a process may terminate or memory may be charged immediately after one snapshot is copied.
        """#)

        DocText("Versioning and exact size").docHeading(1).tocID("versioning-exact-size")

        DocText(#"""
        Version 1 is a complete fixed schema. A short output buffer is `BufferTooSmall`, carries the required byte count in its detail word and writes nothing. An unknown version or a topic that does not match the object's own type is unsupported. The typed helpers treat a short successful answer as no record rather than decoding a prefix, because a partial structure would make absent fields indistinguishable from zero-valued live state.
        """#)

        DocText(#"""
        Reserved bytes in the wire records remain reserved. They are zeroed by the kernel writer and strictly required to be zero by the typed reader: a nonzero reserved byte is impossible version-1 producer state, never forward-compatible payload hidden inside the same schema. Scalar fields whose version-1 enumerations are closed are likewise range-checked before a typed value is returned. A malformed answer is `BadState` rather than a partially plausible lifecycle record; future compatible facts require a new topic version rather than secret reuse of reserved space.
        """#)

        DocText("Ownership boundaries").docHeading(1).tocID("ownership-boundaries")

        DocText(#"""
        Process handles are transferable capability objects, so another process with Inspect can query a process record. Thread handles are deliberately not transferable: the owning process is the only caller whose lock order the kernel can use without inspecting another process's private thread state. A cross-process thread query is therefore unsupported rather than a new synchronization exception. Job information remains queryable through a job handle because job accounting is explicitly a tree-owned capability.
        """#)

        DocText(#"""
        Rights are still object rights. Duplicating a process handle down to Wait does not make its state secret or public; it simply lacks Inspect and the query is `AccessDenied`. Closing the last handle eventually retires the object, so a stale numeric identifier is never a query input: the input is always the live handle capability itself.
        """#)

        DocText("Live accounting").docHeading(1).tocID("live-accounting")

        DocText(#"""
        CPU time and memory figures are not encoded when an object is created. They are read from the scheduler, memory owner or job ledger at query time. A test or composition that charges CPU time to a thread must see that charge in the next thread and process records, and a footprint charge must move the containing job's resident-byte accounting. The figures are exact counters, not sampled estimates, although each record is still only the snapshot described above.
        """#)

        DocText(#"""
        Job resident bytes include the memory charged beneath the job, including kernel memory charged on that job's behalf. Process resident bytes are the memory package's footprint answer for that one process. These are related but intentionally different views: the job value is a tree accounting ceiling input, while the process value describes the process's own memory use.
        """#)

        DocText("Scale rule").docHeading(1).tocID("scale-rule")

        DocText(#"""
        Object information must remain constant in the object being queried. It may not scan every job, process, thread or handle in the machine. Object lookup uses the handle table's one pinned publication, owner lookup uses parallel fixed storage keyed by the object slot, and counts are maintained as objects enter and leave. The only intentionally population-dependent costs belong to lifecycle operations themselves, such as killing a job tree; a read-only info call must not inherit that cost.
        """#)

        DocText("Evidence expectations").docHeading(1).tocID("evidence-expectations")

        DocText(#"""
        Behavioral evidence belongs at the production decoder boundary: LibTessera's five-word `Object.info` entry must reach the kernel's object-property provider, resolve Inspect exactly once, delegate job, process and thread production to the kernel task space, and return typed records whose live accounting changes. The negative matrix must prove exact short-buffer size evidence, no partial write, wrong-topic and future-version refusal, and Inspect denial. Exercising all three instruction-set calling conventions is wire-transport evidence; it is not by itself native hardware acceptance.
        """#)
    }
}
