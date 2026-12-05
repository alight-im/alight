import TarwinBlock
import TarwinDevice
import TarwinDeviceKernel
import TarwinNet
import TarwinSync

/// The owners of the queues behind the paths, as a restart needs them: the
/// block layer, the network stack and the stream subsystem of the composing
/// kernel. A path is named by the value its owner attached it with.
///
/// Every function runs under the device lock (the teardown ones), the
/// restart table's lock and the path table's lock, with preemption
/// disabled: none may sleep, allocate, or reenter the device space, the
/// restart table or the path table. A `with…` function runs `body` once
/// under whatever serializes that queue and returns its answer, or false
/// without running it when it has no such queue. Whatever takes a queue's
/// serialization elsewhere must not take the device lock inside it (a
/// block operation's buffers are retired after the queue is let go).
public protocol DeviceDataPathMachine {
  /// The monotonic clock, in milliseconds.
  mutating func now() -> UInt64

  mutating func withBlockQueue(_ name: UInt64, _ body: (inout PortBlockQueue) -> Bool) -> Bool
  /// Whether the driver instance of the device's current lease has attached
  /// the rings of this queue, so that kept requests can be published to it.
  mutating func blockAttached(_ name: UInt64) -> Bool
  /// The queue's kept requests are scheduled again under a new epoch:
  /// publish them (`PortBlockQueue.publish`) from the block layer's context.
  mutating func blockResumed(_ name: UInt64)
  /// Every operation of the queue has its final status and the queue takes
  /// no more: release them (`PortBlockQueue.release`) from the block layer's
  /// context, then destroy the queue and detach its path.
  mutating func blockEnded(_ name: UInt64)

  mutating func withInterface(
    _ name: UInt64, _ body: (inout InterfaceRegistration) -> Bool
  ) -> Bool
  /// `body` also receives the sink for packets the queue lets go: key, pin
  /// and what became of the packet.
  mutating func withTransmitQueue(
    _ name: UInt64,
    _ body: (inout InterfaceTxQueue, (UInt64, UInt64, TxDisposition) -> Void) -> Bool
  ) -> Bool
  /// `body` also receives the sink for the pins of receive buffers the old
  /// instance held.
  mutating func withReceiveQueue(
    _ name: UInt64, queue: UInt32, _ body: (inout InterfaceRxQueue, (UInt64) -> Void) -> Bool
  ) -> Bool
  /// Whether the driver instance of the device's current lease has attached
  /// the interface's rings.
  mutating func networkAttached(_ name: UInt64) -> Bool
  /// The interface's queues run again under a new epoch: discard what was
  /// keyed to the old one (neighbours, routes) and dispatch.
  mutating func networkResumed(_ name: UInt64)
  /// Every packet of the interface was let go and it takes no more: destroy
  /// it and detach its path.
  mutating func networkEnded(_ name: UInt64)

  /// Tell the clients of the streams the group's driver serves of the gap,
  /// once, with `OVERRUN` (Tarwin §19.6 step 4). False to be asked again.
  mutating func signalStreamGap(group: UInt64) -> Bool
  /// The device of a display, audio or input stream service will not serve
  /// it again: complete what its clients wait for as removed, close the
  /// service object and detach its path. A machine that attaches one of these
  /// paths implements it itself; the source-compatible default below is only
  /// for machines that never attach a stream service.
  mutating func streamEnded(_ name: UInt64, kind: DeviceDataPathKind)
  /// A `TARWIN-D0002` or `TARWIN-D0003` diagnostic (Tarwin §35).
  mutating func report(_ diagnostic: DeviceDiagnostic)
  /// The data paths of `group` are moving again under the lease of `epoch`.
  mutating func resumed(group: UInt64, epoch: UInt64, report: DeviceRestartReport)
}

extension DeviceDataPathMachine {
  /// A block/network-only machine has no stream service object to close.
  /// This empty default exists only to keep those machines source-compatible;
  /// it is not an implementation for a machine that attaches display, audio
  /// or input paths. Such a machine implements the requirement itself and owns
  /// the terminal completion explicitly.
  public mutating func streamEnded(_ name: UInt64, kind: DeviceDataPathKind) {}
}

/// Transparent driver restart carried to the block layer's and the network
/// stack's own queues, and to the display, audio and input stream services
/// (Tarwin §19.6): the `DeviceRestartHardware` a composing kernel gives
/// `KernelDeviceRestarts` and `RestartTeardown`.
///
/// - Step 2: every path of the group stops publishing. `PortBlockQueue`
///   keeps its requests in acceptance order and `InterfaceTxQueue` its
///   packets; nothing completes. A stream needs no kernel queue operation:
///   with its driver dead nothing consumes what clients already queued.
/// - Step 3: once the replacement attached its rings, each block queue
///   moves to a new epoch and schedules what it kept for replay; each
///   interface's queues move to a new epoch, packets already handed to the
///   failed instance are let go as lost in flight (TCP retransmits them),
///   receive buffers come back, and the registration's epoch advances once.
/// - Step 4: when the stream gap is signalled, the group's stream services
///   run under the replacement too.
/// - Step 5, and a device DeviceKit gave up: every request and packet gets
///   its removed status and every stream service is told its device ended.
///
/// A step that is asked again does only what is left of it: a queue that
/// already moved is not moved twice, and an interface's epoch advances once
/// per restart however often the step is retried.
@safe
public struct DeviceDataPathHardware<Machine: DeviceDataPathMachine>: DeviceRestartHardware {
  private let paths: UnsafePointer<DeviceDataPaths>
  public var machine: Machine

  /// `paths` is pinned kernel storage that outlives this value.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(paths: UnsafePointer<DeviceDataPaths>, machine: Machine) {
    unsafe self.paths = paths
    self.machine = machine
  }

  @_semantics("tarwin.context.any")
  public mutating func now() -> UInt64 { machine.now() }

  // Invariant: `paths` is the pinned table.
  @_semantics("tarwin.context.any")
  public mutating func preserve(group: UInt64) -> Bool {
    let paths = unsafe self.paths
    unsafe paths.pointee.lock.lock()
    defer { unsafe paths.pointee.lock.unlock() }
    var at = unsafe paths.pointee.first(of: group)
    while at != -1 {
      let record = unsafe paths.pointee.records[at]
      if record.phase == .running {
        switch record.kind {
        case .block:
          _ = machine.withBlockQueue(record.name) {
            $0.stop()
            return true
          }
        case .network:
          _ = machine.withTransmitQueue(record.name) { queue, _ in
            queue.stop()
            return true
          }
          var queue: UInt32 = 0
          while queue < record.receiveQueues {
            _ = machine.withReceiveQueue(record.name, queue: queue) { queue, _ in
              queue.stop()
              return true
            }
            queue += 1
          }
        case .display, .audio, .input:
          // Stream recovery is owned by the service and its client library;
          // the path records that this generation is owed the replacement's
          // gap signal before it runs again.
          break
        }
        unsafe paths.pointee.records[at].phase = .kept
      }
      at = unsafe paths.pointee.next(of: group, after: at)
    }
    return true
  }

  // Invariant: `paths` is the pinned table.
  @_semantics("tarwin.context.any")
  public mutating func replayBlock(group: UInt64) -> Bool {
    let paths = unsafe self.paths
    unsafe paths.pointee.lock.lock()
    defer { unsafe paths.pointee.lock.unlock() }
    var done = true
    var at = unsafe paths.pointee.first(of: group)
    while at != -1 {
      let record = unsafe paths.pointee.records[at]
      if record.kind == .block, record.phase == .kept {
        // The restart table asks only after the group's DMA was retired and
        // the device reset, so the old instance's backend is drained.
        if machine.blockAttached(record.name),
          machine.withBlockQueue(
            record.name, { $0.recover(removed: false, drainOldBackend: { true }) })
        {
          unsafe paths.pointee.records[at].phase = .running
          machine.blockResumed(record.name)
        } else {
          done = false
        }
      }
      at = unsafe paths.pointee.next(of: group, after: at)
    }
    return done
  }

  // Invariant: `paths` is the pinned table.
  @_semantics("tarwin.context.any")
  public mutating func resumeNetwork(group: UInt64) -> Bool {
    let paths = unsafe self.paths
    unsafe paths.pointee.lock.lock()
    defer { unsafe paths.pointee.lock.unlock() }
    var done = true
    var at = unsafe paths.pointee.first(of: group)
    while at != -1 {
      let record = unsafe paths.pointee.records[at]
      if record.kind == .network, record.phase == .kept {
        if machine.networkAttached(record.name), recoverQueues(record, removed: false),
          machine.withInterface(
            record.name,
            {
              $0.restart()
              return true
            })
        {
          unsafe paths.pointee.records[at].phase = .running
          machine.networkResumed(record.name)
        } else {
          done = false
        }
      }
      at = unsafe paths.pointee.next(of: group, after: at)
    }
    return done
  }

  // Move every queue of an interface out of `stopped`. A queue an earlier,
  // unfinished attempt already moved is left as it is.
  @_semantics("tarwin.context.any")
  private mutating func recoverQueues(_ record: DeviceDataPathRecord, removed: Bool) -> Bool {
    let target: InterfacePhase = removed ? .removed : .running
    var all = machine.withTransmitQueue(record.name) { queue, retire in
      if removed { queue.stop() }
      return queue.phase == target
        || queue.recover(removed: removed, drainOldDomain: { true }, retire: retire)
    }
    var queue: UInt32 = 0
    while queue < record.receiveQueues {
      let moved = machine.withReceiveQueue(record.name, queue: queue) { queue, reclaim in
        if removed { queue.stop() }
        return queue.phase == target
          || queue.recover(removed: removed, drain: { true }, reclaim: reclaim)
      }
      all = all && moved
      queue += 1
    }
    return all
  }

  // Invariant: `paths` is the pinned table.
  @_semantics("tarwin.context.any")
  public mutating func signalStreamGap(group: UInt64) -> Bool {
    guard machine.signalStreamGap(group: group) else { return false }
    let paths = unsafe self.paths
    unsafe paths.pointee.lock.lock()
    defer { unsafe paths.pointee.lock.unlock() }
    var at = unsafe paths.pointee.first(of: group)
    while at != -1 {
      let record = unsafe paths.pointee.records[at]
      if record.phase == .kept {
        switch record.kind {
        case .display, .audio, .input:
          unsafe paths.pointee.records[at].phase = .running
        case .block, .network:
          break
        }
      }
      at = unsafe paths.pointee.next(of: group, after: at)
    }
    return true
  }

  // The device will not serve these paths again: give every request and
  // packet its removed status and end every stream service.
  // Invariant: `paths` is the pinned table.
  @_semantics("tarwin.context.any")
  private mutating func end(group: UInt64) {
    let paths = unsafe self.paths
    unsafe paths.pointee.lock.lock()
    defer { unsafe paths.pointee.lock.unlock() }
    var at = unsafe paths.pointee.first(of: group)
    while at != -1 {
      let record = unsafe paths.pointee.records[at]
      if record.phase != .ended {
        switch record.kind {
        case .block:
          _ = machine.withBlockQueue(record.name) {
            $0.stop()
            return $0.recover(removed: true, drainOldBackend: { true })
          }
          machine.blockEnded(record.name)
        case .network:
          _ = recoverQueues(record, removed: true)
          machine.networkEnded(record.name)
        case .display, .audio, .input:
          machine.streamEnded(record.name, kind: record.kind)
        }
        unsafe paths.pointee.records[at].phase = .ended
      }
      at = unsafe paths.pointee.next(of: group, after: at)
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func completeRemoved(group: UInt64) { end(group: group) }

  @_semantics("tarwin.context.any")
  public mutating func abandon(group: UInt64) { end(group: group) }

  @_semantics("tarwin.context.any")
  public mutating func report(_ diagnostic: DeviceDiagnostic) { machine.report(diagnostic) }

  @_semantics("tarwin.context.any")
  public mutating func resumed(group: UInt64, epoch: UInt64, report: DeviceRestartReport) {
    machine.resumed(group: group, epoch: epoch, report: report)
  }
}
