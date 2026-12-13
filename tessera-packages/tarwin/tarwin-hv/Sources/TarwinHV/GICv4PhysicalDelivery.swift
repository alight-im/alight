// §23.4 host-lane delivery of physical device interrupts into the virtual
// ITS. This is the boundary the kernel's physical interrupt path calls when
// an MSI/MSI-X edge of a device assigned to a virtual machine arrives on a
// host interrupt lane.
//
// The central fact of this boundary is that host-lane receipt is proof of
// non-injection. A physical ITS consumes each message exactly once: either
// it translates the message into a direct vLPI injection of a vPE, or it
// delivers the message to the host interrupt controller. It never does
// both. An edge the kernel observes on its own lane therefore cannot also
// be in flight through hardware direct injection — regardless of what the
// machine's route table believes, and regardless of the in-flight window
// of a route being published or torn down. Routes under reconciliation
// change which lane future edges take at the exact VSYNC boundary of their
// physical command batch, never retroactively, so the delivery decision
// here never consults the route table: an edge that arrived on the host
// lane is software's to deliver exactly once, and delivering it cannot
// duplicate a hardware injection that by construction did not happen.
//
// The reverse assignment binding — which virtual device/event pair a
// physical source denotes — is machine composition evidence, supplied by
// the caller exactly as `GICv4RouteMirror` consumes the forward binding.
// This boundary never invents a binding and never outlives the assignment:
// a machine composition stops routing the physical source here before the
// assignment teardown completes, after which edges of the source are
// unknown-input noise for the host rather than virtual deliveries.
//
// Software delivery itself is `VGicv3ITS.postInterrupt`: the edge latches
// into the coherent virtual translation table or it does not latch at all.
// What this type adds is the exact outcome evidence the machine's wake and
// masking decisions need, because the two architectural drop cases are not
// the same fact. An edge naming no live translation is spurious input the
// guest never asked for; persistent spurious traffic is evidence for
// masking the physical source. An edge whose translation exists but has no
// redistributor target is architecturally blocked input of a guest that
// did ask for the device — masking the source would corrupt the guest's
// device model, because edges after a later MAPC must flow again.

/// The exact outcome of delivering one host-lane physical edge into the
/// virtual interrupt state.
public enum GICv4PhysicalDeliveryOutcome: Equatable, Sendable {
  /// The edge latched as a pending virtual edge of the target vCPU. The
  /// cpu index is the machine's wake evidence: if that vCPU is halted or
  /// running inside the guest, the machine's serialized run admission and
  /// kick composition re-evaluate it, because a pending virtual interrupt
  /// is exactly what idle re-entry waits for. Nothing else is owed here —
  /// how the vCPU leaves the guest or its halt is machine policy, never a
  /// fact this boundary can know.
  case posted(cpu: Int)
  /// A live translation exists for the source but its collection has no
  /// redistributor target. The edge is architecturally blocked rather than
  /// latched, exactly as the virtual ITS requires: it does not become
  /// deliverable retroactively when a later MAPC targets the collection.
  /// The device belongs to the guest, so this outcome is never masking
  /// evidence for the physical source.
  case targetless
  /// No live translation exists for the source: the guest never mapped it
  /// or already discarded it. The edge is consumed exactly once and nothing
  /// becomes visible. Persistent occurrences are the machine's evidence
  /// for masking the physical source, because no virtual state will ever
  /// consume them.
  case unmapped
}

/// The serialized host-lane delivery boundary. Values are stateless
/// evidence carriers like `GICv4RouteMirror`: all mutable ownership stays
/// in the virtual ITS, passed at each operation so the machine's
/// serialization boundary remains explicit.
public struct GICv4PhysicalDelivery: Equatable, Sendable {
  public init() {}

  /// Deliver one physical edge the kernel received on a host interrupt
  /// lane, expressed as the virtual device/event pair of the machine's
  /// assignment binding. The delivery is exactly-once by construction: the
  /// edge either latches into the virtual translation table in this call or
  /// is consumed with its outcome recorded, and repeating the call would
  /// invent a second edge rather than retry the first — a dropped edge is
  /// architecturally final, never a retryable failure.
  ///
  /// The outcome distinguishes the drop cases for the machine's masking
  /// decision; it never reflects the direct-injection route table. See the
  /// file header for why host-lane receipt alone proves the edge was not
  /// direct-injected, making the route table irrelevant to this decision.
  public func deliver(
    its: inout VGicv3ITS, device: UInt32, event: UInt32
  ) -> GICv4PhysicalDeliveryOutcome {
    guard let translation = its.translation(device: device, event: event) else {
      // No deliverable translation. A translation slot the pair names
      // without a redistributor target is the architectural blocked case;
      // anything else — no device, no event in its table, a discarded
      // translation — means no live translation at all.
      return its.translationExists(device: device, event: event) ? .targetless : .unmapped
    }
    // postInterrupt latches exactly when the slot has a redistributor
    // target, which translation() has just proven for this pair inside the
    // same serialized boundary; a refusal here is a violated invariant of
    // the virtual ITS, not a delivery outcome.
    guard its.postInterrupt(device: device, event: event) else {
      preconditionFailure("VGicv3ITS delivery invariant lost: targeted translation refused its edge")
    }
    return .posted(cpu: translation.cpu)
  }
}
