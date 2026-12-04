import LibTesseraTarwin
import TarwinABI

// Work intervals (Tarwin.md section 12.4, decision EX-188): the five
// train-private calls of the bank at 0x10800. They are how the owner of a
// periodic production group — KiraUI, KCoreAnimation, low-latency KMetal
// presentation or the audio service — tells the scheduler which threads work
// to one deadline and when each interval begins and completes. Every entry
// leaves from LibTessera's code (section 10.1).

extension LibTessera {
  /// Train-private: create an empty work interval. Its handle carries Write
  /// (declare intervals) and Manage (change membership), besides the ordinary
  /// handle rights.
  public mutating func workIntervalCreate() throws(TesseraError) -> Handle {
    Handle(raw: try call(TarwinCall.workIntervalCreate).first)
  }

  /// Train-private: make `thread` work to `interval`'s deadlines. A thread
  /// belongs to one interval at a time and must be one the scheduler knows.
  public mutating func workIntervalJoin(
    _ interval: Handle, thread: Handle
  ) throws(TesseraError) {
    _ = try call(TarwinCall.workIntervalJoin, interval.raw, thread.raw)
  }

  /// Train-private: remove `thread` from `interval`. `NotFound` when it is
  /// not a member of this interval.
  public mutating func workIntervalLeave(
    _ interval: Handle, thread: Handle
  ) throws(TesseraError) {
    _ = try call(TarwinCall.workIntervalLeave, interval.raw, thread.raw)
  }

  /// Train-private: declare one interval of the group. `start` is Monotonic;
  /// zero starts now, and the kernel floors a start at the group's last
  /// completion or charge. `deadline` is the Monotonic deadline. The answer
  /// is the epoch that completes exactly this interval. `BadState` when one
  /// is already in progress; `InvalidArgument` when the deadline is not
  /// after the effective start.
  public mutating func workIntervalBegin(
    _ interval: Handle, start: UInt64, deadline: UInt64
  ) throws(TesseraError) -> UInt64 {
    try call(TarwinCall.workIntervalBegin, interval.raw, start, deadline).first
  }

  /// Train-private: mark the in-progress interval `epoch` complete. Its cost
  /// enters the history the scheduler uses for placement and frequency, and
  /// the group's deadline boost ends.
  public mutating func workIntervalComplete(
    _ interval: Handle, epoch: UInt64
  ) throws(TesseraError) {
    _ = try call(TarwinCall.workIntervalComplete, interval.raw, epoch)
  }
}
