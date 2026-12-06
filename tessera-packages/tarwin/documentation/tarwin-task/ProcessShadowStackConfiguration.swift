import DocKit

/// Conceptual documentation for process-owned shadow-stack configuration and
/// its binding to first-entry and machine-context restore evidence.
@DocPage(title: "Process shadow-stack configuration", path: "tarwin/task/process-shadow-stack-configuration")
enum ProcessShadowStackConfigurationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Process creation records the user shadow-stack configuration as immutable process state. This is not a security preference a process can weaken: x64 user CET and rv64 Zicfiss are baseline mechanisms and must be active for launch, while aarch64 GCS is the architecture's optional supplement to pointer-authenticated returns and is active exactly when the machine has FEAT_GCS. The configuration therefore describes the machine-enforced protection the process was admitted under, not a policy chosen by the image.
        """#)

        DocText("First-entry equality").docHeading(1).tocID("first-entry-equality")

        DocText(#"""
        The first user entry cannot be allowed to invent a different control-flow state. `ProcessLaunchValidation` compares the architecture's activation evidence with the immutable launch configuration before constructing a frame. On an aarch64 machine without GCS the valid frame records inactive guarded control stack state; on a machine with GCS that same inactive frame is refused. On x64 and rv64 an inactive user shadow stack is never valid because absence of the hardware mechanism means the machine itself is outside Tarwin's admitted baseline.
        """#)

        DocText("Context-switch ownership").docHeading(1).tocID("context-switch-ownership")

        DocText(#"""
        Shadow-stack activation is process-owned access-control state in the same sense as process keys, memory tagging, vscale and the system-call range. A switch between threads of one process may retain installed process state only when all of those values are exactly equal. A same process identifier with a different shadow-stack configuration is corrupt evidence and fails closed rather than being treated as a compatible thread switch. Thread-owned state remains separate: each thread still has its own user shadow-stack allocation proof, kernel stack evidence, TCB pointer and lazy extended-vector save mask.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        This package proves the exact composition boundary. It does not probe CPU features, program CET, GCS or Zicfiss control registers, or lay out shadow memory in the process address space; architecture and loader owners supply those machine proofs. The behavioral tests prove that missing mandatory mechanisms refuse launch admission, optional aarch64 absence produces a valid inactive configuration, forged activation mismatches are refused, and process-state comparison carries the configuration across machine-context restore.
        """#)
    }
}
