import DocKit

/// Conceptual guide to machine and execution admission: the validation
/// boundaries after cryptographic authentication, where independent machine,
/// train and installation evidence decides what artifact bytes never can.
@DocPage(title: "Machine and execution admission", path: "tarwin/image/machine-admission")
enum MachineAdmissionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Cryptographic authentication answers one question: these bytes are what their signer released. It never answers the next ones — whether the machine may run them, whether the current train admits them, whether the CPU has every feature the image requires, whether the process's scalable-vector scale is compatible, whether the signer may grant the entitlements the image asks for. Those answers are machine facts, and artifact bytes cannot supply them without circularity: an image that vouches for the machine it runs on has vouched for nothing. The admission boundaries of `tarwin-image` therefore take every machine fact as explicit independent input and never infer one from the artifact or the host.
        """#)

        DocText("Execution admission").docHeading(1).tocID("execution-admission")

        DocText(#"""
        `admitNativeImageForExecution` is the hosted composition of the loader's production execution admission over one image. It preserves the artifact's structural, role and finalization evidence, then applies independently supplied facts exactly once: the current train, canonical train revocations and a trusted instant, architecture-baseline support, the canonical trusted CPU-feature encoding, the process scalable-vector scale, the signer entitlement policy, the installation kind, device-key provenance and developer mode. The result is either the loader's exact refusal cause — delivery-unit expiry, other-train construction, unsupported CPU features, vector-scale mismatch, signature refusal, unauthorized entitlement — or the signed entitlement mask the loader derives. The mask is evidence of what the signature grants; the boundary deliberately never turns a signer-class label into execution authority by itself.
        """#)

        DocText(#"""
        `tarwin-image-verify --execute` exposes that boundary without inferring any fact from artifact bytes or the host machine. Every input is explicit: `--current-train`, `--architecture-baseline`, `--trusted-features` as the canonical wire encoding, `--process-vscale`, the entitlement policy, installation kind, device-key provenance and developer mode. An admitted report carries the signed entitlement mask as a stable key=value line; a refusal exits nonzero with the loader's exact cause. Release automation can therefore ask the admission question of an artifact built anywhere, against the machine evidence of a device population, without either side guessing.
        """#)

        DocText("The judge-once shape").docHeading(1).tocID("the-judge-once-shape")

        DocText(#"""
        Section 7.2 gives a kernel one judge-once shape: machine-independent facts are fixed once per image, while each process's scalable-vector scale is a per-process question. `admitNativeImageForSharedExecution` applies the same authentication, train, CPU, entitlement and installation evidence without naming a process scale. Its success token pins the admitted byte snapshot and loader inspection, derives the signed entitlement mask as immutable evidence and answers each later process scale through `processScaleRefusal` with the exact `TVISA-RT-0002` result.
        """#)

        DocText(#"""
        The shape matters because the alternative is either reauthentication per process — cryptographic cost that grows with process count for no new evidence — or a weakened boundary that forgets the byte snapshot and answers questions about mutable memory. The pinned snapshot means the answer always concerns the bytes admission actually judged. `admissionForProcessScale` composes that per-process answer into the same admitted-or-refused shape a one-shot caller uses, so neither the kernel nor a hosted caller maintains two divergent admission implementations.
        """#)

        DocText("Boot-set machine admission").docHeading(1).tocID("boot-set-machine-admission")

        DocText(#"""
        Boot-set verification can also prove device-target coherence when given explicit machine evidence through `BootSetMachineEvidence`: the current train, the architecture-baseline answer, the canonical trusted CPU-feature wire bytes of the complete-machine intersection and the fixed process scale tarboot admits early processes at. Non-kernel members follow tarboot's production signed-native structural boundary, deterministic native-image admission order and exact refusal payloads. The kernel member receives the stricter machine half of measured-kernel installation: exact TIR train, architecture baseline, trusted CPU features and scalable-vector admission, because a kernel built for another train or an unsupported feature set must be refused before any placement decision exists.
        """#)

        DocText(#"""
        The boundary deliberately uses tarboot's own train, target-feature and scalable-vector admission primitives rather than reimplementing them. A mirrored admission rule would drift; the production primitives cannot. It is validation evidence only: placement, relocation, measurement, image-policy admission and memory writes remain tarboot's production transaction, so nothing in the verification path can be mistaken for a partial boot. Absent the machine-evidence input, verification reports machine admission as not requested rather than weakening the evidence claim — a report that silently skipped the machine question would read as a machine pass.
        """#)

        DocText(#"""
        `tarwin-image-verify --boot-set --machine-admission` carries the same explicit inputs. The report's machine-admission line distinguishes target admission established from evidence not requested, and a refusal is a typed command failure naming the member and the exact tarboot-equivalent cause. Scale is part of the contract: machine admission of the largest driver inventory adds no further member-extent copies beyond the one contiguous storage ELF verification requires per image, so verification cost stays in the member bytes themselves rather than in copies of the archive.
        """#)

        DocText("Why independence is the security property").docHeading(1).tocID("why-independence-is-the-security-property")

        DocText(#"""
        Every input to these boundaries is evidence of the machine, not of the artifact. The trusted-feature encoding comes from trusted CPU observation or composition. The train comes from the device. The process scale comes from the process being created. The revocations and trusted instant come from the installation. None of it is read from the image being judged, because the image is precisely the thing under judgement. This is what makes admission a boundary rather than a formality: a forged or replayed artifact cannot dilute machine evidence it never touches, and a valid artifact on the wrong machine fails with the exact cause instead of being bent into compatibility.
        """#)
    }
}
