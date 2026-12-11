// What the drivers here share: a device whose state is whatever its control
// methods last said, read again when firmware notifies the device and when
// its client asks.

import Synchronization
import TarwinDeviceKit

enum ACPIPowerPhase: Sendable { case running, suspended, stopped, removed }

/// The first reading of a device being offered. Firmware that does not
/// answer yet (its embedded controller may not be up) does not keep the
/// device from being offered: it reads as unknown and is asked again on the
/// next notification or request.
func started<Reading>(_ watch: Watch<Reading>) {
  if case .failure(let error) = watch.refresh(everything: true) {
    watch.log.write(level: .error, category: "firmware", message: "device not read: \(error)")
  }
}

/// One device's last reading and the way to make another. Evaluations of
/// one device never interleave; the signal to the reader is given outside
/// the lock.
final class Watch<Reading: Equatable & Sendable>: Sendable {
  /// `everything` asks for what rarely changes as well.
  typealias Load = @Sendable (
    _ methods: any ACPIDeviceMethods, _ previous: Reading, _ everything: Bool
  ) throws(DriverError) -> Reading

  struct State {
    var phase = ACPIPowerPhase.running
    var reading: Reading
    var generation: UInt64 = 0
    var timestamp: UInt64 = 0
    /// The reading is not what firmware would say: the last evaluation
    /// failed, or the device was notified while suspended.
    var stale = true
    /// A notification that is itself runtime evidence arrived while the
    /// device was suspended. Such an event must wake clients after resume
    /// even when every control method answers exactly as it did before.
    var signalAfterResume = false
    var evaluations: UInt64 = 0
    var failures: UInt64 = 0
  }

  let methods: any ACPIDeviceMethods
  let environment: any ACPIPowerEnvironment
  let slot: DeviceSlotHandle
  let log: any DriverLog
  private let unknown: Reading
  private let load: Load
  private let state: Mutex<State>

  init(
    methods: any ACPIDeviceMethods, environment: any ACPIPowerEnvironment,
    slot: DeviceSlotHandle, log: any DriverLog, unknown: Reading, load: @escaping Load
  ) {
    self.methods = methods
    self.environment = environment
    self.slot = slot
    self.log = log
    self.unknown = unknown
    self.load = load
    state = Mutex(State(reading: unknown))
  }

  private func refusal(_ phase: ACPIPowerPhase) -> DriverError? {
    switch phase {
    case .running: nil
    case .suspended: ACPIPowerRefusal.suspended
    case .stopped, .removed: .deviceRemoved
    }
  }

  private func sampled(_ state: State) -> Sampled<Reading> {
    Sampled(
      reading: state.reading, generation: state.generation,
      timestampNanoseconds: state.timestamp)
  }

  /// Evaluates. A device firmware does not answer for reads as unknown
  /// rather than as it last was. Whether the reading changed.
  private func evaluate(_ state: inout State, everything: Bool) -> (Bool, DriverError?) {
    state.evaluations += 1
    state.timestamp = environment.timestampNanoseconds()
    let next: Reading
    var failure: DriverError?
    do throws(DriverError) {
      next = try load(methods, state.reading, everything || state.stale)
      state.stale = false
    } catch {
      next = unknown
      failure = error
      state.stale = true
      state.failures += 1
    }
    guard next != state.reading else { return (false, failure) }
    state.reading = next
    state.generation += 1
    return (true, failure)
  }

  var last: Result<Sampled<Reading>, DriverError> {
    state.withLock { state in
      if state.phase == .stopped || state.phase == .removed { return .failure(.deviceRemoved) }
      return .success(sampled(state))
    }
  }

  /// Runs one control operation inside the device's firmware serialization.
  /// Runtime control methods are not readings, but they share the same AML
  /// object and therefore must never interleave with a refresh or another
  /// control operation.
  func control<Success>(
    whileSuspended: Bool = false,
    _ operation: (any ACPIDeviceMethods) throws(DriverError) -> Success
  ) -> Result<Success, DriverError> {
    state.withLock { state in
      if state.phase == .suspended && whileSuspended {
        // The caller is preparing the device for resume. Holding the same
        // firmware lock across that preparation is what keeps it ordered
        // before the first post-resume object evaluation.
      } else if let error = refusal(state.phase) {
        return .failure(error)
      }
      do throws(DriverError) {
        return .success(try operation(methods))
      } catch {
        return .failure(error)
      }
    }
  }

  /// Reads the device now. A failed evaluation is the caller's error; the
  /// reading it leaves is the unknown one.
  func refresh(everything: Bool = false) -> Result<Sampled<Reading>, DriverError> {
    let (result, changed) = state.withLock {
      state -> (Result<Sampled<Reading>, DriverError>, Bool) in
      if let error = refusal(state.phase) { return (.failure(error), false) }
      let (changed, failure) = evaluate(&state, everything: everything)
      return (failure.map { .failure($0) } ?? .success(sampled(state)), changed)
    }
    if changed { environment.signalChange(slot) }
    return result
  }

  /// Firmware notified the device. While suspended the device is read once
  /// resumed. `event` means the notification is itself runtime evidence, not
  /// merely a hint to re-read methods: clients are signalled even if the
  /// refreshed reading is unchanged, after resume if necessary. Returns
  /// whether clients were signalled.
  @discardableResult
  func notified(everything: Bool, event: Bool = false) -> Bool {
    let outcome = state.withLock { state -> (Bool, DriverError?) in
      switch state.phase {
      case .running:
        let outcome = evaluate(&state, everything: everything)
        return (outcome.0 || event, outcome.1)
      case .suspended:
        state.stale = true
        state.signalAfterResume = state.signalAfterResume || event
        return (false, nil)
      case .stopped, .removed: return (false, nil)
      }
    }
    if let error = outcome.1 {
      log.write(level: .error, category: "firmware", message: "device not read: \(error)")
    }
    if outcome.0 { environment.signalChange(slot) }
    return outcome.0
  }

  func suspend() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .running else { return .failure(ACPIPowerRefusal.notStarted) }
      state.phase = .suspended
      return .success(())
    }
  }

  /// Back from sleep, where anything may have happened to the device.
  func resume() -> Result<Void, DriverError> {
    let outcome = state.withLock { state -> (evaluation: (Bool, DriverError?), signal: Bool)? in
      guard state.phase == .suspended else { return nil }
      state.phase = .running
      let signal = state.signalAfterResume
      state.signalAfterResume = false
      return (evaluate(&state, everything: true), signal)
    }
    guard let outcome else { return .failure(.invalidRequest("device is not suspended")) }
    if let error = outcome.evaluation.1 {
      log.write(level: .error, category: "firmware", message: "device not read: \(error)")
    }
    if outcome.evaluation.0 || outcome.signal { environment.signalChange(slot) }
    return .success(())
  }

  func close(removed: Bool) { state.withLock { $0.phase = removed ? .removed : .stopped } }

  func summary() -> String {
    state.withLock { state in
      "phase \(state.phase) generation \(state.generation) evaluations \(state.evaluations)"
        + " failures \(state.failures)" + (state.stale ? " stale" : "")
    }
  }

  var evaluations: UInt64 { state.withLock { $0.evaluations } }
}
