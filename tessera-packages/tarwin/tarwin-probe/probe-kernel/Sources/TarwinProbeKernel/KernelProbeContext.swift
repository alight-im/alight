import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinProbe
import TarwinSyscall

/// The kernel's context for `Probe.attach` of one thread (Tarwin §27.4):
/// the native call context and the probe space. It conforms to
/// `ProbeAttachContext`, so `ProbeAttachCalls` composes over it directly.
@safe
public struct KernelProbeContext<M: ProbeCallMachine> {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelProbeSpace>

  /// `space` is the pinned probe space of the kernel `calls` belongs to.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(calls: KernelCallContext<M>, space: UnsafePointer<KernelProbeSpace>) {
    self.calls = calls
    unsafe self.space = space
  }

  /// The attach, with the `Probe` resource pinned as `resource` and, for a
  /// packet or endpoint filter, the `Network` resource pinned as `network`:
  /// every step up to the object that owns the claimed but not yet
  /// hit-visible attachment. `attachProbe` performs the final arming commit
  /// only after installing the object's handle.
  // Invariant: `space` and `calls.process` are pinned storage the
  // initializers were promised; the slot is this call's alone from `take`
  // to `publish` or `give`; headers are read while pinned.
  private func attach(
    resource: UnsafePointer<ObjectHeader>, network: UnsafePointer<ObjectHeader>?,
    hook: ProbeHook, point identifier: UInt64,
    image address: UInt64, imageBytes: UInt64, names: InlineArray<64, UInt64>, mapCount: Int
  ) -> Made {
    let space = unsafe self.space
    let machine = calls.machine
    let policy = unsafe space.pointee.policy
    let signatureBytes = Int(ProbeDeviceSignatureLayout.bytes)
    guard unsafe space.pointee.resources.pointee.authorizes(resource.pointee, kind: .probe) else {
      return .refused(.accessDenied)
    }
    if probeHookUsesNetworkAuthority(hook) {
      guard let network = unsafe network,
        unsafe space.pointee.resources.pointee.authorizes(network.pointee, kind: .network)
      else { return .refused(.accessDenied) }
    } else if unsafe network != nil {
      return .refused(.invalidArgument)
    }
    guard let point = unsafe space.pointee.hooks.pointee.point(identifier),
      unsafe point.pointee.hook == hook
    else { return .refused(.invalidArgument) }
    guard unsafe !point.pointee.owned else { return .refused(.alreadyExists) }
    // A probe signed under the static worst-case bound is executable only
    // when the machine can enforce that bound on every CPU a hook can run
    // on. Check this composition evidence before copying or authenticating
    // attacker-controlled bytes; an unarmed meter reads zero twice and would
    // otherwise look like a zero-cost hit.
    guard machine.probeInstructionMetersArmed(cpus: policy.cpus) else {
      return .refused(.unsupported)
    }
    guard imageBytes <= UInt64(unsafe space.pointee.imageSlotBytes) else {
      return .refused(.limit)
    }
    guard let slot = unsafe space.pointee.take() else { return .refused(.limit) }
    let room = unsafe space.pointee.image(slot)
    let length = Int(imageBytes) - signatureBytes
    let copied = unsafe UnsafeMutableRawBufferPointer(rebasing: room[0..<Int(imageBytes)])
    let bytes = unsafe UnsafeRawBufferPointer(rebasing: room[0..<length])
    let signature = unsafe UnsafeRawBufferPointer(rebasing: room[length..<Int(imageBytes)])
    let read: (UInt64) -> UInt8 = { unsafe bytes[Int($0)] }

    var refusal = ProbeAttachOutcome.invalidArgument
    var inner = calls
    var attachment = ProbeAttachment()
    var made: UnsafePointer<ObjectHeader>? = nil
    work: do {
      guard unsafe inner.readBytes(from: address, into: copied) else { break work }
      // Authentication and canonical inspection are one machine admission
      // operation over the kernel's copy. In particular the layout below is
      // the same parse the verifier inspected after signature validation;
      // attach never combines a positive standing bit with a second,
      // unauthenticated parse of attacker-controlled bytes.
      let layout: ProbeImageLayout
      let manifest: ProbeManifest
      switch unsafe machine.probeImageAdmission(
        image: bytes, signature: signature, architecture: policy.architecture,
        hardening: policy.hardening, train: policy.train)
      {
      case .authentic(let admittedLayout, let admittedManifest):
        layout = admittedLayout
        manifest = admittedManifest
      case .unsigned:
        refusal = .accessDenied
        break work
      case .malformed:
        break work
      case .busy:
        refusal = .busy
        break work
      }
      guard
        manifest.mapCount == UInt64(mapCount),
        let header = unsafe space.pointee.makeHeader(slot, ownerJob: calls.process.pointee.job)
      else { break work }
      let attached: Bool
      if probeHookUsesNetworkAuthority(hook), let network = unsafe network {
        attached = unsafe attachSignedProbeFilter(
          TarwinCall.probeAttach, &attachment, at: point.pointee,
          resource: resource.pointee, network: network.pointee,
          resources: space.pointee.resources.pointee,
          probeObject: header.pointee, module: UInt64(slot + 1),
          imageLength: UInt64(length), imageRead: read,
          architecture: policy.architecture, hardening: policy.hardening, train: policy.train,
          cpus: policy.cpus, byteQuota: policy.byteQuota,
          attachmentMap: { index in
            // The map's memory object is pinned and its owner built here;
            // whatever the attachment then refuses is undone below.
            guard index < UInt64(mapCount),
              let shape = manifest.map(index, read: { read(layout.manifestOffset + $0) }),
              let plan = ProbeMapBackingPlan(
                shape: shape, cpus: policy.cpus, byteQuota: policy.byteQuota)
            else { return nil }
            let lead = shape.kind == .ring ? UInt64(KernelProbeSpace.ringSlotsOffset) : 0
            let found = unsafe resolve(
              &inner, names[Int(index)], kind: TarwinKind.memory,
              need: TarwinRights.read | TarwinRights.write
            ) { memory -> UInt64 in
              guard let pinned = unsafe machine.pinProbeMap(memory, bytes: plan.bytes + lead) else {
                return 0
              }
              let object = unsafe memory.pointee.koid
              if unsafe space.pointee.bind(
                slot, Int(index), shape: shape, object: object, memory: pinned, machine: machine)
              {
                return object
              }
              machine.unpinProbeMap(pinned.token)
              return 0
            }
            switch found {
            case .refused(let outcome):
              refusal = outcome
              return nil
            case .value(let object):
              return object == 0 ? nil : ProbeMapObject(object: object, shape: shape)
            }
          },
          pinMap: { unsafe space.pointee.boundMap(slot, object: $0) },
          unpinMap: { _ in },
          verifyAndPin: { _, _ in
            unsafe space.pointee.load(
              slot, layout: layout, hook: hook, maps: mapCount, machine: machine)
          },
          unpin: { _ in unsafe space.pointee.unload(slot, machine: machine) })
      } else {
        attached = unsafe attachSignedProbeImage(
          TarwinCall.probeAttach, &attachment, at: point.pointee,
          resource: resource.pointee, resources: space.pointee.resources.pointee,
          probeObject: header.pointee, module: UInt64(slot + 1),
          imageLength: UInt64(length), imageRead: read,
          architecture: policy.architecture, hardening: policy.hardening, train: policy.train,
          cpus: policy.cpus, byteQuota: policy.byteQuota,
          attachmentMap: { index in
            // The map's memory object is pinned and its owner built here;
            // whatever the attachment then refuses is undone below.
            guard index < UInt64(mapCount),
              let shape = manifest.map(index, read: { read(layout.manifestOffset + $0) }),
              let plan = ProbeMapBackingPlan(
                shape: shape, cpus: policy.cpus, byteQuota: policy.byteQuota)
            else { return nil }
            let lead = shape.kind == .ring ? UInt64(KernelProbeSpace.ringSlotsOffset) : 0
            let found = unsafe resolve(
              &inner, names[Int(index)], kind: TarwinKind.memory,
              need: TarwinRights.read | TarwinRights.write
            ) { memory -> UInt64 in
              guard let pinned = unsafe machine.pinProbeMap(memory, bytes: plan.bytes + lead) else {
                return 0
              }
              let object = unsafe memory.pointee.koid
              if unsafe space.pointee.bind(
                slot, Int(index), shape: shape, object: object, memory: pinned, machine: machine)
              {
                return object
              }
              machine.unpinProbeMap(pinned.token)
              return 0
            }
            switch found {
            case .refused(let outcome):
              refusal = outcome
              return nil
            case .value(let object):
              return object == 0 ? nil : ProbeMapObject(object: object, shape: shape)
            }
          },
          pinMap: { unsafe space.pointee.boundMap(slot, object: $0) },
          unpinMap: { _ in },
          verifyAndPin: { _, _ in
            unsafe space.pointee.load(
              slot, layout: layout, hook: hook, maps: mapCount, machine: machine)
          },
          unpin: { _ in unsafe space.pointee.unload(slot, machine: machine) })
      }
      if attached { unsafe made = header }
    }
    guard let made = unsafe made else {
      unsafe space.pointee.unload(slot, machine: machine)
      unsafe space.pointee.releaseMaps(slot, machine: machine)
      unsafe space.pointee.give(slot)
      return .refused(refusal)
    }
    unsafe space.pointee.publish(slot, attachment, point: identifier)
    return unsafe .made(made)
  }
}

extension KernelProbeContext: ProbeAttachContext {
  // Invariant: The destination is the provider's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  public mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe calls.readBytes(from: address, into: UnsafeMutableRawBufferPointer(destination))
  }

  // Invariant: `space` is pinned storage the initializer was promised; the
  // new header is this call's alone until the handle is installed, and its
  // reference is dropped exactly once.
  public mutating func attachProbe(
    resource: UInt64, hook: UInt64, point: UInt64, image: UInt64, imageBytes: UInt64,
    maps: UInt64, mapCount: UInt64, network: UInt64
  ) -> ProbeAttachOutcome {
    let machine = calls.machine
    let space = unsafe self.space
    unsafe space.pointee.settle(machine: machine)
    guard hook <= UInt64(UInt8.max), let family = ProbeHook(rawValue: UInt8(hook)), point != 0,
      mapCount <= 64, imageBytes > ProbeDeviceSignatureLayout.bytes,
      probeHookUsesNetworkAuthority(family) == (network != 0)
    else { return .invalidArgument }
    // The map names, copied once. A map named twice matches no manifest.
    var names = InlineArray<64, UInt64>(repeating: 0)
    let count = Int(mapCount)
    if count != 0 {
      var reader = calls
      let read = unsafe withUnsafeMutableBytes(of: &names) { bytes in
        unsafe reader.readBytes(
          from: maps, into: UnsafeMutableRawBufferPointer(rebasing: bytes[0..<count * 8]))
      }
      guard read else { return .invalidArgument }
      var index = 1
      while index < count {
        var earlier = 0
        while earlier < index {
          if names[earlier] == names[index] { return .invalidArgument }
          earlier += 1
        }
        index += 1
      }
    }
    let context = self
    var outer = calls
    let header: UnsafePointer<ObjectHeader>
    let found = unsafe resolve(
      &outer, resource, kind: TarwinKind.resource, need: TarwinRights.inspect
    ) { probeHeader -> Resolved<Made> in
      guard probeHookUsesNetworkAuthority(family) else {
        return .value(
          unsafe context.attach(
            resource: probeHeader, network: nil, hook: family, point: point, image: image,
            imageBytes: imageBytes, names: names, mapCount: count))
      }
      var networkResolution = context.calls
      return unsafe resolve(
        &networkResolution, network, kind: TarwinKind.resource, need: TarwinRights.inspect
      ) { networkHeader in
        unsafe context.attach(
          resource: probeHeader, network: networkHeader, hook: family, point: point, image: image,
          imageBytes: imageBytes, names: names, mapCount: count)
      }
    }
    switch found {
    case .refused(let outcome): return outcome
    case .value(.refused(let outcome)): return outcome
    case .value(.value(.refused(let outcome))): return outcome
    case .value(.value(.made(let made))): unsafe header = made
    }
    // Installation of the object's handle is the transaction commit. The
    // hook point was claimed while the image, maps and object were built but
    // is not armed until that handle exists, so no hit can enter an
    // attachment whose system call fails. Should arming itself fail, close
    // the just-installed capability in the same table mutation before the
    // creator reference is dropped; destruction settlement then removes the
    // never-visible claim and returns `.limit` below.
    let name: UInt64? = calls.withWriter { table, lifecycle in
      var installed: UInt64? = nil
      if case .installed(let candidate) = unsafe table.install(
        header, rights: ProbeObjectRights.maximum)
      {
        if unsafe space.pointee.commitAttachment(header) {
          installed = candidate
        } else {
          _ = unsafe table.closeDetailed(candidate) { retired in
            unsafe lifecycle.retire(retired)
          }
        }
      }
      if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
      return installed
    }
    guard let name else {
      unsafe space.pointee.settle(machine: machine)
      return .limit
    }
    return .ok(name)
  }
}

/// Resolve one publication of a caller handle to an object of `kind`
/// carrying `need` and run `body` on that same pinned object. Type and
/// rights are one atomic handle-table resolution: two independent lookups
/// could otherwise observe different publications when another thread
/// closes and reuses the table cell, and even a same-kind replacement is not
/// the object whose type was first proved. `withTypedObject` preserves the
/// required §9.3.2 type-before-rights refusal ordering inside that one
/// resolution.
// Invariant: The header handed to `body` is the pinned one.
private func resolve<M: ProbeCallMachine, R>(
  _ calls: inout KernelCallContext<M>, _ name: UInt64, kind: UInt32, need: UInt64,
  _ body: (UnsafePointer<ObjectHeader>) -> R
) -> Resolved<R> {
  switch unsafe calls.withTypedObject(named: name, kind: kind, need: need, body) {
  case .invalidHandle: return .refused(.invalidHandle)
  case .wrongType: return .refused(.wrongType)
  case .accessDenied: return .refused(.accessDenied)
  case .value(let value): return .value(value)
  }
}

/// A handle resolved, or why the call is refused.
private enum Resolved<R> {
  case value(R)
  case refused(ProbeAttachOutcome)
}

/// What became of an attach whose `Probe` resource handle resolved.
@safe
private enum Made {
  case refused(ProbeAttachOutcome)
  case made(UnsafePointer<ObjectHeader>)
}
