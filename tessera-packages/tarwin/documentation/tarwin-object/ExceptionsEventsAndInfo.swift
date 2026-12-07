import DocKit

/// Conceptual documentation of the smaller object-package surfaces: exact
/// exception causes and their diagnostic codes, event and event-pair endpoint
/// lifetime, the boot-time resource population handed to tessera.init, and
/// the object information topics whose wire records are the kernel's answer
/// to introspection.
///
/// This is a subsystem page for `tessera-packages/tarwin/tarwin-object`,
/// covering Tarwin specification section 11.4 (synchronous user faults), the
/// event objects of section 9.2, the boot-resource handoff of section 9.4
/// and the object information records of LibTessera sections 3.5, 7.2 and
/// 11.2. It is conceptual documentation: requirement-by-requirement status
/// lives in the coverage ledger and mechanism choices in the package
/// decision ledger.
@DocPage(title: "Tarwin exceptions, events and object information", path: "tarwin/object-exceptions-events-info")
enum ExceptionsEventsAndInfo {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Exceptions as exact causes").docHeading(1).tocID("exceptions")

        DocText(#"""
        A synchronous user fault reaches the object package as an architecture-neutral cause, never as a raw machine error register. Trap-table lookup and architecture fault decoding happen below this layer; by the time a cause exists it is exactly one of the enumerated kinds — a page not mapped, a permission failure, an alignment fault, an undefined instruction, a breakpoint, a TIR trap carrying its code, or one of the integrity mechanisms: forward-edge or return-address integrity, the stack protector, the stack-overflow guard, a tag check, pointer authentication, a control-flow fault or a shadow-stack violation. This enumeration is the complete vocabulary because delivery, backtrace capture and diagnostic publication must never guess what a machine meant.
        """#)

        DocText(#"""
        Only some causes carry a TIR runtime diagnostic code, and the mapping is a property of the cause rather than of the hardware mechanism that raised it. Section 11.4 names codes for the forward-edge and return-address integrity checks, the stack protector, the stack-overflow guard and the tag check; a shadow-stack violation is the architectural backward-edge return-address integrity failure TVISA names, so it carries the return-address code. Generic machine-control faults never acquire a runtime code merely because the same hardware mechanism can also implement a listed TIR check: pointer authentication and generic control-flow faults are not by themselves proof of that check, and mapping them anyway would publish diagnostic evidence the fault does not support. The distinction is what keeps the diagnostic catalogue exact — a code means the check it names, not the mechanism that happened to catch it.
        """#)

        DocText("Events and event pairs").docHeading(1).tocID("events")

        DocText(#"""
        Standalone events and linked event pairs share one registry record per creation, because their endpoint lifetime rules are the same shape: each endpoint is an ordinary object with its own header, signals and handle population, while the registry record owns the paired relationship without a cross-reference between the two objects that would keep either end alive. Object lifetime stays where object lifetime belongs — headers, references and close counting — and the registry acts on exact last-handle transitions through copied koid evidence, so the closing table may already have dropped the final object reference when the registry learns of it. The user-signal vocabulary of an event is exactly the manually signalable mask its kind defines, and the initial rights ceiling comes from the same centralized default-created rights table every object kind uses.
        """#)

        DocText("Boot resources").docHeading(1).tocID("boot-resources")

        DocText(#"""
        The kernel's fixed boot-resource population is created as one edge. Ten resource objects — one per privileged authority kind — are constructed, registered exactly once in the resource directory and sealed before userspace exists. Failure is honest about where it stopped: insufficient caller storage, identity exhaustion at a named kind, or a registration refusal that removes and destroys whatever the edge had already made before returning. Partial publication is impossible because the population either exists complete and sealed or does not exist.
        """#)

        DocText(#"""
        The handoff to tessera.init installs exactly ten handle names in the first process's table, indexed by the fixed population order. Zero is never a valid handle, so a zero member of the handoff record is impossible evidence rather than a sparse population: a successful handoff never exposes one. The handles carry exactly the resource rights ceiling — Transfer and Inspect — because the authority must move once from init to its one service and never duplicate. Everything privileged the system does later traces back to these ten names, which is why the creation edge is boot-fatal rather than a service startup error.
        """#)

        DocText("Object information topics").docHeading(1).tocID("info")

        DocText(#"""
        Object information is serialized explicitly in little-endian byte order at fixed offsets; Swift field layout is never part of the ABI. ThreadInfo version 1 is exactly LibTessera section 7.2's 48-byte record, ProcessInfo version 1 the 96-byte record of section 11.2, JobInfo version 1 its own 48-byte record, and HandleInfo the 32-byte record of section 3.5. Every write validates the complete input — topic version, value ranges, output capacity — before touching the destination, because a rejected topic must never become a partial output write, and bytes beyond the required record in a larger caller buffer are spare capacity that remains untouched. Transitional kernel phases report honestly through the public vocabulary: a stopping or cleaning process reads as running, because the public state becomes terminated only when cleanup has finished and the terminal signal and accounting state are really visible.
        """#)
    }
}
