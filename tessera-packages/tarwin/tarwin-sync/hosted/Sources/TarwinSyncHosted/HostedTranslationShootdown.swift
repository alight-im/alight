import TarwinArchHostedMachine
import TarwinSync

/// The hosted machine binding of cross-core translation shootdowns.
///
/// `TranslationShootdown` owns the exact generation ordering and completion
/// evidence. This binding supplies the three architecture operations that
/// the coordinator deliberately does not own: broadcast invalidation where
/// the translation unit has it, local invalidation on the initiating CPU,
/// and inter-processor delivery through the hosted machine's remote-call
/// interrupt. A remote CPU serves only its own mailbox ticket, invalidates
/// only its own translation cache, and acknowledges after that invalidation.
///
/// The object pins the coordinator, one mailbox per machine CPU and the
/// captured-target scratch for its whole lifetime. Destruction order is the
/// reverse dependency order: the coordinator dies before the storage it
/// references.
public final class HostedTranslationShootdown: @unchecked Sendable {
  public let machine: HostedMachine
  public let unit: HostedTranslationUnit

  private let states: UnsafeMutablePointer<TranslationShootdownCpuState>
  private let references: UnsafeMutableBufferPointer<TranslationShootdownCpuReference>
  private let targetScratch: UnsafeMutableBufferPointer<Int>
  private let coordinator: UnsafeMutablePointer<TranslationShootdown>

  /// Nil when `unit` does not belong to `machine` or the coordinator's
  /// fixed storage cannot describe the machine's CPUs.
  public init?(machine: HostedMachine, unit: HostedTranslationUnit) {
    guard unit.machine === machine else { return nil }
    let count = machine.cpuCount
    let states = UnsafeMutablePointer<TranslationShootdownCpuState>.allocate(capacity: count)
    let references = UnsafeMutableBufferPointer<TranslationShootdownCpuReference>.allocate(
      capacity: count)
    let targetScratch = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
    targetScratch.initialize(repeating: -1)
    for index in 0..<count {
      states.advanced(by: index).initialize(to: TranslationShootdownCpuState())
      references.baseAddress?.advanced(by: index).initialize(
        to: TranslationShootdownCpuReference(UnsafePointer(states.advanced(by: index))))
    }

    guard let made = TranslationShootdown(
      cpus: UnsafeBufferPointer(references), targetScratch: targetScratch)
    else {
      for index in 0..<count {
        references.baseAddress?.advanced(by: index).deinitialize(count: 1)
        states.advanced(by: index).deinitialize(count: 1)
      }
      targetScratch.deinitialize()
      targetScratch.deallocate()
      references.deallocate()
      states.deallocate()
      return nil
    }
    let coordinator = UnsafeMutablePointer<TranslationShootdown>.allocate(capacity: 1)
    coordinator.initialize(to: consume made)

    self.machine = machine
    self.unit = unit
    self.states = states
    self.references = references
    self.targetScratch = targetScratch
    self.coordinator = coordinator
  }

  deinit {
    coordinator.deinitialize(count: 1)
    coordinator.deallocate()
    for index in 0..<machine.cpuCount {
      references.baseAddress?.advanced(by: index).deinitialize(count: 1)
      states.advanced(by: index).deinitialize(count: 1)
    }
    targetScratch.deinitialize()
    targetScratch.deallocate()
    references.deallocate()
    states.deallocate()
  }

  private func validRange(identifier: UInt16, address: UInt64, pageCount: Int) -> Bool {
    let pageBytes = UInt64(unit.pageBytes)
    let pageShift = UInt64(unit.pageBytes.trailingZeroBitCount)
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard Int(identifier) < unit.identifierCount,
      pageCount > 0,
      address & (pageBytes - 1) == 0,
      address < limit
    else { return false }
    return UInt64(pageCount) <= (limit - address) >> pageShift
  }

  /// Start invalidating one page range under one address-space identifier
  /// on exactly the supplied target CPUs. The target buffer is copied by the
  /// coordinator before this returns and need not outlive the call.
  ///
  /// The result is the coordinator's exact generation state: `.complete` is
  /// the only form that permits backing reuse, while `.pending` requires a
  /// later completion poll. `.failed` means no such evidence exists; it is
  /// never a licence to reuse backing even though some CPUs may already have
  /// invalidated. `pause` shapes only coordinator scratch-gate contention,
  /// never cache invalidation, remote delivery or completion waiting.
  @unsafe
  @discardableResult
  public func beginRangeInvalidation(
    pause: () -> Void = {},
    identifier: UInt16, address: UInt64, pageCount: Int,
    initiatingCpu: Int, targets: UnsafeBufferPointer<Int>
  ) -> TranslationShootdownStart {
    guard machine.currentCPU == initiatingCpu,
      validRange(identifier: identifier, address: address, pageCount: pageCount)
    else {
      return .invalid
    }
    return unsafe coordinator.pointee.beginInterrupts(
      pause: pause,
      initiatingCpu: initiatingCpu,
      targets: targets,
      broadcastAvailable: unit.hasBroadcast,
      broadcastInvalidate: { _ in
        unit.invalidateBroadcast(identifier: identifier, address: address, pageCount: pageCount)
      },
      localInvalidate: { _ in
        unit.invalidateLocal(identifier: identifier, address: address, pageCount: pageCount)
      },
      sendIpi: { cpu, _ in
        let accepted = machine.remoteCall(on: CollectionOfOne(cpu), wait: false) { target in
          _ = self.coordinator.pointee.serveTargetInterrupts(
            on: target,
            invalidate: { _ in
              self.unit.invalidateLocal(identifier: identifier, address: address, pageCount: pageCount)
            },
            mask: { self.machine.maskInterrupts() },
            restore: { self.machine.restoreInterrupts($0) })
        }
        return accepted == 1
      },
      mask: { machine.maskInterrupts() },
      restore: { machine.restoreInterrupts($0) })
  }

  /// Start invalidating every cached translation of one address-space
  /// identifier on exactly the supplied target CPUs. The same completion
  /// contract and gate-relaxation scoping as `beginRangeInvalidation` apply.
  @unsafe
  @discardableResult
  public func beginIdentifierInvalidation(
    pause: () -> Void = {},
    identifier: UInt16, initiatingCpu: Int, targets: UnsafeBufferPointer<Int>
  ) -> TranslationShootdownStart {
    guard machine.currentCPU == initiatingCpu, Int(identifier) < unit.identifierCount else {
      return .invalid
    }
    return unsafe coordinator.pointee.beginInterrupts(
      pause: pause,
      initiatingCpu: initiatingCpu,
      targets: targets,
      broadcastAvailable: unit.hasBroadcast,
      broadcastInvalidate: { _ in
        unit.invalidateBroadcast(identifier: identifier)
      },
      localInvalidate: { _ in
        unit.invalidateLocal(identifier: identifier)
      },
      sendIpi: { cpu, _ in
        let accepted = machine.remoteCall(on: CollectionOfOne(cpu), wait: false) { target in
          _ = self.coordinator.pointee.serveTargetInterrupts(
            on: target,
            invalidate: { _ in self.unit.invalidateLocal(identifier: identifier) },
            mask: { self.machine.maskInterrupts() },
            restore: { self.machine.restoreInterrupts($0) })
        }
        return accepted == 1
      },
      mask: { machine.maskInterrupts() },
      restore: { machine.restoreInterrupts($0) })
  }

  /// Poll the active generation. The scan is the coordinator's captured
  /// target list, never unrelated CPUs. `pause` shapes only a contended
  /// scratch-gate entry; it is not a completion wait policy.
  public func completion(pause: () -> Void = {}) -> TranslationShootdownCompletion {
    coordinator.pointee.completionInterrupts(
      pause: pause,
      mask: { machine.maskInterrupts() }, restore: { machine.restoreInterrupts($0) })
  }

  /// Withdraw a published generation that machine ownership has proved
  /// cannot finish. This is recovery evidence, never invalidation evidence:
  /// backing depending on the abandoned ticket remains unsafe until a repair
  /// generation completes. `pause` shapes only scratch-gate contention.
  public func abandon(pause: () -> Void = {}) -> TranslationShootdownAbandonment {
    coordinator.pointee.abandonInterrupts(
      pause: pause,
      mask: { machine.maskInterrupts() }, restore: { machine.restoreInterrupts($0) })
  }
}
