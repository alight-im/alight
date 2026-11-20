import TarwinArchHosted
import TarwinMM
import TarwinMMHosted
import TarwinObject

extension KernelState {
  /// Host pressure callbacks may arrive on a dispatch queue. Only publish a
  /// pending level here; the kernel worker performs all memory and lifecycle
  /// mutation under the kernel lock.
  func noteHostPressure(_ level: HostPressureLevel) {
    lock.withLock {
      guard !stopped else { return }
      pendingHostPressureLevel = level
    }
  }

  /// Service one queued host-pressure transition. Hosted XNU owns compression
  /// and exposes no byte-exact critical-threshold feedback; the pressure level
  /// is therefore the authoritative recovery signal. A complete Tarwin-side
  /// reclamation pass is attempted at Warning and Critical. Because Critical
  /// cannot be proven recovered synchronously, fail closed and apply the
  /// §13.10 victim policy after that pass.
  func serviceMemoryPressure() {
    guard let level = pendingHostPressureLevel else { return }
    pendingHostPressureLevel = nil
    hostPressureLevel = level
    guard level != .normal else { return }

    var processIDs: [UInt64: TarwindProcessID] = [:]
    var bands: [UInt64: UInt8] = [:]
    var spaces: [HostedPressureAddressSpace] = []
    let memoryObjects = memoryObjectFootprints()
    let ipcBuffers = ipcBufferFootprints()
    let fixedMetadata = fixedMetadataFootprints()
    for (processID, record) in processes {
      guard record.execution.pointee.exit == nil, let hosted = record.hosted,
        hosted.exitState != .reaped,
        let policy = jobTree.pointee.policy(record.execution.pointee.job)
      else { continue }
      let koid = record.processHeader.pointee.koid
      processIDs[koid] = processID
      bands[koid] = policy.jetsamBand
      let exact = exactFootprint(
        of: record, memoryObjects: memoryObjects, ipcBuffers: ipcBuffers,
        fixedMetadata: fixedMetadata)
      let additional = exact >= hosted.space.footprint ? exact - hosted.space.footprint : 0
      spaces.append(HostedPressureAddressSpace(
        id: koid, band: policy.jetsamBand, additionalFootprint: additional,
        limit: policy.footprint, space: hosted.space))
    }
    guard !spaces.isEmpty else { return }

    do {
      let result = try HostedJetsam.handle(
        level, addressSpaces: spaces,
        signal: { koid, notice in
          guard let processID = processIDs[koid], let record = processes[processID] else { return }
          record.lastPressureNotice = notice
          pressureNoticeSink?(koid, notice)
        },
        reclaimed: { false },
        terminate: { event in
          guard let processID = processIDs[event.process] else { return }
          terminateForJetsam(event, processID: processID, band: bands[event.process] ?? 0)
        })
      let systemMemoryRemaining = spaces.contains { $0.band == 6 && $0.footprint != 0 }
      if result == .noEligibleProcess, level == .critical, systemMemoryRemaining {
        memoryPressureMisconfigured()
      }
    } catch {
      host.console("memory pressure handling failed: \(error)")
      stopped = true
    }
  }

  func terminateForJetsam(
    _ event: HostedJetsamEvent, processID: TarwindProcessID, band: UInt8
  ) {
    let reason: JetsamReason = event.reason == .footprintLimit ? .footprintLimit : .memoryPressure
    if jetsamLedger.pointee.record(
      koid: event.process, band: band, bytes: event.footprint, reason: reason) == nil {
      host.console("jetsam evidence ledger full for process \(event.process)")
    }
    if let pressureTerminationHandler {
      pressureTerminationHandler(event, processID)
    } else {
      _ = requestProcessExit(processID, cause: TaskExit(.outOfMemory, code: 0))
    }
  }

  /// §13.10 makes a configuration that requires jetsam of system-critical
  /// memory a panic. The hosted panic byte stream is diagnostic text for
  /// Tessera.app; hardware panic-register capture is not part of layer zero.
  func memoryPressureMisconfigured() {
    let message = "memory pressure critical with no non-critical victim"
    host.console(message)
    host.panic(record: Array(message.utf8))
    stopped = true
  }
}
