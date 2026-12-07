import DocKit

/// Conceptual documentation of Tarwin handles, handle tables and rights:
/// the capability vocabulary, the fixed handle-table machinery, derivation
/// rules and the enforcement boundary.
///
/// This is the subsystem page for the handle and rights halves of
/// `tessera-packages/tarwin/tarwin-object`, covering Tarwin specification
/// section 9.3 and the rights model behind it.
@DocPage(title: "Tarwin handles and rights", path: "tarwin/object-handles")
enum HandlesAndRights {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A handle is a process-local capability name: a 64-bit value that is meaningful only inside one process's handle table. Handles are never global identifiers and never authority by themselves. The kernel resolves a handle by looking it up in the exact process table that the calling context names, checking the object's kind before its rights, and distinguishing the three failure outcomes — no such handle, wrong object type, missing rights — because each is a different programming error and the specification requires them told apart.
        """#)

        DocText("Handle value layout").docHeading(1).tocID("layout")

        DocText(#"""
        The handle value packs a table slot index with a generation and a per-process salt. The salt is chosen randomly when the process is created so that handle values are not predictable across processes. Process creation draws one fresh word from the composition's cryptographic entropy source and encodes only its low eight bits; if that randomness is unavailable creation fails closed rather than substituting a counter, clock, process identifier or other predictable bits. Malformed backing is validated before the draw, so entropy is spent only on a process that can exist. The generation makes a closed name stale forever, because a slot reused by a later installation carries a different generation and the old value fails lookup exactly. An entry whose generation space is exhausted is retired and never named again rather than allowing a name to repeat: the specification's never-reused rule is kept at the cost of the slot. Zero is never a valid handle.
        """#)

        DocText("The handle table").docHeading(1).tocID("table")

        DocText(#"""
        Each process has one fixed-capacity handle table in caller-pinned storage. The capacity ceiling comes from the job policy, narrowed monotonically down the job tree, and is never raised by a child. Lookups run inside a read epoch so a resolution never waits behind writers; mutations hold the writer lock. Installation retains both the object reference and the handle reference atomically with the table edge, so an object cannot be destroyed while a capability to it exists, and the kill-on-close transition counts exactly closeable capabilities.
        """#)

        DocText(#"""
        Nothing in the table scales with unrelated population. Installation, lookup, close and derivation are exact slot operations or bounded index probes; there is no scan of other processes, other objects or unused capacity in any hot path. Free slots are intrusive chains inside the fixed storage, so the table never allocates.
        """#)

        DocText("Handle inspection").docHeading(1).tocID("handle-info")

        DocText(#"""
        Handle.info is inspection of the local capability, not an operation on the object and not authority over it. The read-epoch table edge copies the live cell's object kind, rights and object identifier as one consistent publication snapshot and deliberately does not pin the object or require any right on the handle. Its wire form is exactly the 32-byte LibTessera record: type and reserved zero in the first word, rights in the second, object identifier in the third and zero in the fourth. Short user storage receives no partial publication, and a stale generation or foreign salt is simply invalid even when its slot has since been reused.
        """#)

        DocText("Rights").docHeading(1).tocID("rights")

        DocText(#"""
        Rights are a 64-bit bitmask on the capability, never on the object. Bits 0 through 15 are the generic rights, bits 16 through 31 are type-specific, and bits 32 through 63 are reserved. TarwinObjectRights centralizes the object-independent ceiling rules and creation vocabulary: Memory's natural creation extra is Map, a Node's four independent filesystem extras are added only when the creation path proves the process is entitled to them, and Presence can never carry Duplicate or Transfer even though they are generic rights. Thread creation is a different kind of exception: Thread.spawn does not receive the generic default mask narrowed afterward, but exactly Wait | Inspect | Manage | SetProperty | Duplicate, with Transfer absent because threads never cross processes and with no Read, Write or Signal authority invented by the central model. An object's maximum rights are fixed at creation and bound every capability ever installed for it: no derivation can amplify a capability beyond either the rights of the capability being derived or the object's maximum. Behavioral coverage probes the complete 64-bit numbering rather than only the generic prefix: every defined low bit, including the type-specific half, must pass a positive/negative exact-subset enforcement pair, and every reserved high bit must fail closed before an object carrying it can be created.
        """#)

        DocText(#"""
        Derivation is monotonic reduction. Duplicate produces a second handle naming the same object with at most the same rights. Replace is a downgrade of the same capability rather than close-plus-create: the object identity of the capability never changes across replacement, and operations already admitted keep their exact terminal ownership while their revocation identity migrates to the replacement name, so closing that replacement later cancels precisely the surviving work the narrowed capability inherited. A successful replacement publishes exact evidence inside its table edge: the invalidated generation, replacement generation and both masks are copied as `HandleReplacementPublication`, so selective revocation never re-resolves a dead generation or guesses a conservative withdrawal mask. That migration uses fixed hash buckets only as an index; exact owner/handle equality remains the membership rule, and a same-bucket replacement advances each survivor's key in place so bounded migration cannot relink a survivor behind its own scan cursor. When the replacement selects another bucket, survivors precede admissions that already used the replacement name because those admissions are necessarily younger; exact cancellation order therefore survives the merge. Both derivations refuse amplification and object-ceiling violations by construction, because the derivation operation computes the intersection and refuses the empty or widening cases.
        """#)

        DocText("Enforcement boundary").docHeading(1).tocID("enforcement")

        DocText(#"""
        Enforcement happens at resolution, once per operation admission: the pinned object and the rights it was admitted under travel with the operation, so the hot path never re-resolves the handle. Rights removed later affect future admissions and revoke exactly the operations whose admitted rights intersect the rights withdrawn; operations that do not intersect are undisturbed. A blocked Object.wait is one of those operations, with an admission-time dependency on Wait rather than a scheduler-only sleep outside capability accounting. This is what makes rights reduction a precise instrument rather than a wholesale cancellation of the object's work.
        """#)

        DocText(#"""
        The resolution fast path is read-only and epoch-protected: a lookup pins the object inside the caller's read epoch and the pin is dropped after the operation is admitted or refused. Type checking precedes rights checking so that a handle naming the wrong kind of object is always a type error even when the caller also lacks rights, keeping error evidence deterministic and preventing rights probing across types.
        """#)

        DocText("Generic object calls").docHeading(1).tocID("generic-calls")

        DocText(#"""
        Handle.info, Handle.closeMany, Handle.duplicate, Handle.replace, Object.setName, Object.info, Object.signal, Object.wait and Object.waitAsync share one admission plane in the object package. Handle inspection resolves the exact local publication without requiring rights, copies it as one consistent snapshot and writes exactly the 32-byte wire record or nothing. Batch close works over an immutable kernel-private input copy in list order: every valid entry gets the same invalidation-before-reference-drop close edge, invalid entries never stop later entries, and the batch reports InvalidHandle if any entry was invalid. Duplicate and replace share the table's atomic derivation edge; RIGHTS_SAME is meaningful only for duplicate, while replacement remains one downgraded capability rather than close plus create. `ObjectGenericCalls.replaceDetailed` is the exact propagation form: success returns the copied publication evidence produced after invalidation of the old generation and publication of its replacement, while refusal leaves no evidence behind. The object plane resolves the exact published handle once under the read epoch, checks type before rights where the call has a type domain, validates the centralized mask or topic vocabulary, and only then invokes the object-specific edge while the object pin is still live. A name publication therefore cannot bypass SetProperty or UTF-8 validation, an info topic cannot be written through a capability without Inspect or under the wrong object type's topic, a manual signal cannot reach a non-Event object or a foreign mask, and a wait cannot be armed without Wait or with signals its object kind does not define. The object-specific half still owns what is genuinely specific: linked EventPair target selection, topic state serialization, blocking sleep ownership and observer registration. In the revocation composition neither wait shape is re-admitted by hand: ObjectRightsLifetime.waitBlocking and waitAsync consume this generic resolution, enter the exact object's lock, derive the revocation object identity from the pinned header and revalidate the same handle generation before occupying operation or observer capacity.
        """#)

        DocText(#"""
        Keeping admission shared is a correctness boundary rather than a convenience wrapper. Object implementations receive an already authenticated pinned object and produce only their domain result; they never reimplement handle resolution with slightly different error ordering or forget one of the generic rights. The pin is dropped after that domain edge returns, so object-specific code may use the object under its object lock but never retains the address as authority. Admission cost remains one generation-checked table lookup and fixed vocabulary arithmetic, independent of object, process and table population.
        """#)

        DocText("Kernel entitlement words").docHeading(1).tocID("entitlements")

        DocText(#"""
        Rights and entitlements are separate authority planes. A handle right authorizes use of one capability; an entitlement bit is process-wide evidence decoded from the executable's signed note and narrowed by every applicable job ceiling. The effective set is the intersection, never the union, and a zero requirement is not a valid entitlement check. Job-policy denials are applied when that ceiling is computed: DENY_NETWORK removes every kernel network-endpoint bit including raw and VPN access, while DENY_JIT removes dynamic-code authority. A child job may narrow the ceiling but cannot widen it again.

        The upper half of the entitlement word is not a general GPU capability namespace. It carries exactly seven independent KMetal operation bits in the specification's order — render, compute, video decode, video encode, protected, low-latency present and performance — occupying bits 32 through 38. The `tessera.kmetal.` prefix is not a wildcard grant, bit 39 and every higher bit are reserved, and one operation never implies another. GPU drivers query those exact operation bits through the kernel entitlement surface; the object package's responsibility is to make unsigned or reserved upper-word evidence unrepresentable in the effective set.
        """#)

        DocText("Boot-resource distribution").docHeading(1).tocID("boot-resources")

        DocText(#"""
        The ten privileged Resource objects are created by the kernel at boot, but creation alone is not capability distribution. A separate atomic handoff preflights the complete fixed population and tessera.init's table capacity, then installs one full Transfer+Inspect capability for every resource in the fixed kind order. tessera.init receives Transfer because its specified role is to pass each resource to the one service that needs it; Transfer is removed only when that service-bound move is installed, never from init's own bootstrap capability. If the population shape or table preflight fails, no handle is installed; if fixed-storage corruption makes a late installation fail, precisely the handles already installed are closed again. Applications never receive these capabilities directly.
        """#)
    }
}
