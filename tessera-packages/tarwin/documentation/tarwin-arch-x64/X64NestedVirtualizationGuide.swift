import DocKit

/// Conceptual documentation for x64 nested-virtualization discovery evidence.
@DocPage(title: "x64 nested virtualization evidence", path: "tarwin/arch-x64/nested-virtualization")
enum X64NestedVirtualizationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's hypervisor may expose nested virtualization only when the hardware supplies an exact control architecture for it. On x64 that architecture is not a generic nested-virtualization bit. Intel evidence is VMCS shadowing through the VMX true-capability controls; AMD evidence is the set of SVM interception facts needed to run a guest hypervisor's own SVM operations exactly. The architecture package owns discovery and machine-wide intersection of those facts. tarwin-hv owns the nested engine, guest admission and the decision of what a virtual machine is allowed to see.
        """#)

        DocText("Why discovery is architectural evidence").docHeading(1).tocID("architectural-evidence")

        DocText(#"""
        A guest hypervisor is not merely a guest that happens to execute privileged instructions. It observes control registers, interrupt state, nested translations and virtualization instructions whose behavior must survive an outer and inner boundary without confusing their ownership. Treating nested support as a boolean copied from a vendor feature list would hide exactly the facts that determine whether that behavior is implementable. The x64 evidence layer therefore keeps CPUID, firmware-control and capability-MSR facts separate and fail-closed.
        """#)

        DocText(#"""
        The evidence is also per processor until composition proves otherwise. A machine-wide feature exists only when every online CPU carries compatible evidence. `X64NestedVirtualizationEvidenceSet` performs that intersection in fixed storage; CPU identity, duplicate exclusion and the decision to admit or confine a heterogeneous processor remain enumerator and composition responsibilities.
        """#)

        DocText("Intel VMCS shadowing").docHeading(1).tocID("vmx")

        DocText(#"""
        VMX discovery begins with CPUID.1:ECX[5], but the instruction-family bit is insufficient. IA32_VMX_BASIC must report the true-capability-control model and hardware shadow-VMCS support. The true primary capability must allow activation of secondary controls, and the architectural secondary-capability MSR at 0x48b must allow the VMCS-shadowing control. There is no TRUE secondary-control MSR; 0x48f is TRUE exit capability and is never a substitute. Legacy primary capability is likewise never substituted when the true-control model is absent because it does not carry the architectural allowed-one contract Tarwin uses for exact admission.
        """#)

        DocText(#"""
        IA32_FEATURE_CONTROL is preserved as a three-state fact. Locked with VMX enabled outside SMX is usable current machine state. Unlocked is not yet enabled, but it is reachable through Tarwin's cold-start activation because activation atomically publishes lock plus outside-SMX enable before any VMX instruction executes. Locked with VMX disabled is terminal firmware refusal. These states are deliberately not collapsed: an unlocked machine can be activated once, while a locked-off machine cannot be repaired by software during the boot.
        """#)

        DocText(#"""
        The architecture therefore exposes two different predicates. `reachableThroughColdActivation` describes the hardware and firmware closure before activation; `usableInCurrentMachineState` additionally requires the locked-enabled state that strict hypervisor admission sees after activation. This separation prevents discovery from either pretending activation has already happened or treating a repairable unlocked register as permanent refusal.
        """#)

        DocText("AMD nested SVM interception").docHeading(1).tocID("svm")

        DocText(#"""
        AMD CPUID has no independent bit meaning "nested SVM". Nested SVM is the hypervisor's use of architectural SVM interception for a guest hypervisor. The evidence closure is consequently the same exact host machinery the interception requires: SVM itself, no VM_CR.SVMDIS firmware lockout, at least two implemented ASIDs, nested paging, next-RIP save, flush-by-ASID, decode assists and AVIC. Missing any one fact means nested SVM is unavailable rather than partially present.
        """#)

        DocText(#"""
        ASID count is intersected by minimum because machine-wide allocation cannot use identifiers that exist on only some processors. Firmware disablement is poisonous in the opposite direction: once any CPU is locked off, that machine-wide mode is unavailable even if every other CPU is fully capable. Feature bits survive intersection only when both sides enumerate them.
        """#)

        DocText("Contradictory families fail closed").docHeading(1).tocID("contradiction")

        DocText(#"""
        Real x64 processors enumerate VMX or SVM, not both as independent host control architectures. The evidence value nevertheless preserves both sides. If a virtualized or malformed platform makes both look usable, `uniqueUsableControlArchitecture` returns nil instead of choosing the vendor preferred by probe order. The same nil result means no usable architecture. Hypervisor composition can distinguish those cases by inspecting the preserved VMX and SVM evidence, but it cannot accidentally inherit an arbitrary choice.
        """#)

        DocText(#"""
        Heterogeneous machines follow the same rule. If one processor supplies only VMX evidence and another only SVM evidence, machine-wide evidence contains neither family. That is a composition refusal or a confinement decision, never license to move one nested guest between incompatible control architectures.
        """#)

        DocText("Boundary with tarwin-hv").docHeading(1).tocID("hypervisor-boundary")

        DocText(#"""
        Discovery does not expose nested virtualization. It does not shadow a VMCS, intercept VMRUN, construct an outer or inner control object, allocate ASIDs or VMIDs, wire interrupt virtualization, or decide which virtual machine may use the feature. Those operations belong to tarwin-hv and to kernel composition. The architecture surface supplies the facts those layers must not guess, together with target-native reading of the executing CPU's CPUID and MSRs in the freestanding kernel build.
        """#)

        DocText(#"""
        Host tests pin the complete VMX true-control closure, the three feature-control states, exact intersection and poisoning behavior, every required SVM interception bit, minimum-ASID intersection, contradictory-family refusal, empty-set behavior and a 1,024-CPU machine-wide fold. They are behavioral evidence for the evidence algebra, not proof that a physical machine can run a nested guest; that proof still requires the hypervisor implementation and target execution evidence.
        """#)
    }
}
