import DocKit

/// Conceptual documentation for the train-private process-creation options
/// record and its canonical kernel-side validation boundary.
@DocPage(title: "Process creation options", path: "tarwin/task/process-create-options")
enum ProcessCreateOptionsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `Process.create` is the Launcher's private creation edge, not the application-facing asynchronous `Process.launch` request. Its options record carries the executable node, the bootstrap channel, application and team identity, requested entitlements, the main-thread stack request, signer class and the developer-mode/main-process evidence under which the Launcher is acting. Those bytes are authority-bearing input: accepting them commits the kernel to constructing an address space, handle table, process object and suspended main thread, while failure must leave the Launcher's bootstrap channel and every other object exactly where it was. `ProcessCreateOptionsWire` and `ProcessCreateOptionsContract` give the task package one canonical validation boundary for that copied input.
        """#)

        DocText("The fixed record is validated before interpretation").docHeading(1).tocID("fixed-record-validation")

        DocText(#"""
        Version one is exactly 64 bytes: executable at byte zero, bootstrap channel at byte eight, application and team identifiers, requested entitlements, stack size, a 32-bit signing source, 32-bit flags and a zero reserved word. Zero is never a valid handle, so executable and bootstrap zero are malformed even before type and rights resolution. Unknown signing-source values, unknown flag bits, nonzero reserved bytes and an absent default stack are refused before any semantic contract exists. The record length must be exact because a copied syscall buffer is evidence of version-one input; trailing bytes are not a harmless extension unless a later wire version defines them.
        """#)

        DocText("Signer class and developer mode are evidence, not preferences").docHeading(1).tocID("signer-developer-evidence")

        DocText(#"""
        The signing source uses the same signer-class encoding as the launch contract. A developer-certificate image may be created only with developer-mode evidence; without it creation fails closed. The inverse is not true: developer mode does not reclassify release, platform or device software as a development build. This distinction preserves the memory-tagging and startup-authority rules that depend on immutable signer identity while avoiding the false claim that the machine's development configuration changes what an image is.
        """#)

        DocText("Entitlements are an intersection").docHeading(1).tocID("entitlement-intersection")

        DocText(#"""
        The Launcher's requested entitlement bits are not authority by themselves. A bit survives process creation only when the executable's authenticated signed note declares it and the job's inherited entitlement ceiling offers it. The exact result is therefore the intersection of request, executable declaration and job ceiling. Intersection is total rather than an error: a valid process may hold no entitlement bits. What creation may never do is treat a requested but undeclared or disallowed bit as process authority.
        """#)

        DocText("Process identity is assigned after admission").docHeading(1).tocID("kernel-assigned-identity")

        DocText(#"""
        The options record deliberately contains no process identifier. The kernel assigns that identifier when it makes the process object; accepting one from the Launcher would let user input claim or collide with another object's identity. Once the object owner supplies the nonzero koid, the normalized contract forms the immutable `ProcessIdentity` consumed by `ProcessLaunchContract`: application, process, team, signer class, developer mode and main-process designation all come from the same validated creation input rather than from independent downstream hints.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Behavioral tests prove exact fixed-layout decoding and encoding, malformed-shape refusals, default-stack resolution, developer-signature evidence, entitlement intersection and kernel-assigned identity composition, plus bounded repeated validation. The contract does not itself resolve object types or rights, authenticate the executable, copy user memory, build the address space, install the bootstrap channel or commit the process handle. Those remain explicit object, loader, memory, architecture and syscall composition edges; this boundary ensures they all consume the same interpretation of the Launcher's creation input.
        """#)
    }
}
