import TarwinArchHosted
import TarwinTaskTransport

/// The exit watch retains the child capability until waitpid has reaped it.
struct HostedProcessWatch {
  let process: TarwindProcessID
  let task: SpawnedTask
  var exitObserved = false
}

extension KernelState {
  /// Called with the kernel lock held, after exit events and on subsequent ticks.
  func serviceHostedProcessExits() {
    let ready = hostedProcessWatches.filter { $0.value.exitObserved }
    for (token, watch) in ready {
      switch watch.task.reapIfExited() {
      case .failure(let error):
        host.console("unable to reap process \(watch.process.value): \(error)")
        stopped = true
        return
      case .success(false):
        continue
      case .success(true):
        hostedProcessWatches.removeValue(forKey: token)
      }
      hostedProcessReaped(watch.process, task: watch.task)
    }
  }

  func hostedProcessReaped(_ process: TarwindProcessID, task: SpawnedTask) {
    guard let record = processes[process], let hosted = record.hosted,
      hosted.task === task else { return }
    hosted.exitState = .reaped
    // A fault callback owns the exit cause until its termination result is
    // published. It will finish cleanup if this event won the race.
    if hosted.faultPending { return }
    if record.execution.pointee.exit != nil && record.execution.pointee.threadCount == 0 {
      cleanupProcessIfReady(process, terminateHosted: false)
    } else {
      failHostedProcess(process, reason: "host task exited unexpectedly") { .success(()) }
    }
  }
}
