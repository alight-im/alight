import DocKit

/// Conceptual documentation of Tarwin Resource objects and kernel
/// entitlements: how boot-time privileged authority is represented as object
/// identity rather than user integers, how the resource directory is created
/// and sealed, and how signed-image entitlements narrow through job policy
/// into a process's effective set.
///
/// This is a subsystem page for `tessera-packages/tarwin/tarwin-object`,
/// covering Tarwin specification sections 9.4 (Resource objects), 9.5
/// (entitlements) and the KMetal operation entitlements of section 25.4. It
/// is conceptual documentation: the requirement-by-requirement status lives
/// in the coverage ledger and the mechanism choices in the package decision
/// ledger.
@DocPage(title: "Tarwin resources and entitlements", path: "tarwin/object-resources")
enum ResourcesAndEntitlements {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Resource objects").docHeading(1).tocID("resources")

        DocText(#"""
        Some authority in Tarwin is deliberately not a right bit. Section 9.4 names ten privileged authorities — launch, device root, namespace, power, clock, debug, probe, security, network and hypervisor — and each exists exactly once in a boot. The object package represents each as a Resource object: an ordinary kernel object with identity, references and a rights ceiling, whose authority comes from being the unique registered object of its resource kind rather than from any capability bit a handle could carry. The distinction matters because rights travel with duplication while these authorities must not: a Resource object's maximum rights are exactly Transfer and Inspect, so the handle can move once from tessera.init to its one service but can never be duplicated into a second home.
        """#)

        DocText(#"""
        The ResourceDirectory is the boot-time singleton registry that binds kinds to object identities. Registration is creation-only and sealed at the end of kernel boot: after sealing no registration edge exists at all, so late authority cannot appear. Registration validates the complete shape — the object must really be of the resource kind, carry exactly the required rights ceiling, hold a kind slot that is still empty and share its identity with no other registered resource — because one object answering as two resource kinds would be an authority-confusion primitive. Every check is against the object's never-reused koid, so a destroyed resource cannot authorize a later object that happens to occupy recycled storage, and destruction of one resource writes no slot another resource uses.
        """#)

        DocText(#"""
        Authority checks are exact identity questions asked after ordinary type and rights resolution. A privileged syscall provider resolves the caller's handle to its object through the normal handle machinery and then asks the directory whether this exact object is the registered resource of the required kind. The object identity is the authority; user integers, slot numbers and handle values are not. The directory's registration query exists only for diagnostics and destruction paths and is never an authority surface, which keeps the difference visible at every call site: one spelling grants authority, the other merely observes registration. Because object identity is never reused and each kind has exactly its numbered slot, authority checks are constant-time and the registry is fixed caller storage with no hidden allocation.
        """#)

        DocText("Entitlements").docHeading(1).tocID("entitlements")

        DocText(#"""
        Entitlements are the kernel-internal bitset form of the authority signed into an executable image. The loader decodes signed image notes before this bitset ever reaches process or job policy, so the kernel never interprets image bytes at enforcement time. The low bits carry the train authorities of section 9.5 — dynamic code generation, the network endpoint roles, hypervisor, realtime scheduling, extended memory limits and the power wake and wake-lock grants — while bits 32 through 38 carry the seven exact KMetal operation entitlements of section 25.4 in their fixed operation order. The KMetal bits are independent: the shared name prefix is not a wildcard, no reserved upper bit is a GPU grant, and GPU drivers query them through the kernel entitlement surface rather than the kernel's object gates interpreting them.
        """#)

        DocText(#"""
        A process's effective entitlement set is an intersection, never a union: the executable's signed bits narrowed by the job ceiling, masked to the bits the train defines. Job ceilings are themselves narrowed by denial bits descending the job tree — a network denial covers every kernel-network endpoint entitlement including raw and VPN access, and a JIT denial strips dynamic code generation — so a job can only ever tighten what its ancestry and its processes' images allow. Enforcement requires every required bit to survive that intersection, and a zero requirement is rejected rather than trivially true, because an omitted check and a passing check must never share a code path. Reserved bits outside the valid mask are not entitlement evidence, so a future bit can never be smuggled into a positive answer by a process running on a train that does not define it.
        """#)
    }
}
