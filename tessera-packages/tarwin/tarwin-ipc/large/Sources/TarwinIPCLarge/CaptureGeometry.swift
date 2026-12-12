/// Fixed-storage geometry of the copy-on-write capture table used by a
/// kernel channel composition. Every entry of every channel queue can hold
/// one copy-on-write capture at once, so a table sized for the whole channel
/// space never turns an otherwise writable queue slot into memory-manager
/// exhaustion merely because smaller captures are still queued elsewhere.
/// In a depth-selecting space `messagesPerChannel` is the maximum depth
/// (`KernelChannelSpace.messages`), never the smaller standard prefix:
/// every channel slot may be created at the extended depth.
///
/// This is arithmetic over the composition's fixed sizing only. It does not
/// allocate and its cost does not grow with the number of channels.
public func largeMessageCaptureTableCapacity(
  channelCount: Int, messagesPerChannel: Int
) -> Int? {
  guard channelCount >= 0, messagesPerChannel >= 0 else { return nil }
  guard channelCount <= Int.max / 2 else { return nil }
  let queues = channelCount * 2
  guard messagesPerChannel == 0 || queues <= Int.max / messagesPerChannel else { return nil }
  let slots = queues * messagesPerChannel
  // MessageCaptureTable tokens carry a slot in 32 bits and reserve zero as
  // the absence of a capture, so the table itself admits fewer than 2^32
  // records. A kernel large enough to reach this boundary must partition its
  // channel spaces rather than overflowing token arithmetic.
  guard slots < Int(UInt32.max) else { return nil }
  return slots
}

/// Whether the capture-table capacity covers the channel geometry. Split
/// from `largeMessageCaptureTableCapacity` so a composition whose storage is
/// chosen by policy can validate it at boot without guessing the arithmetic.
public func largeMessageCaptureTableCovers(
  capacity: Int, channelCount: Int, messagesPerChannel: Int
) -> Bool {
  guard capacity >= 0,
    let required = largeMessageCaptureTableCapacity(
      channelCount: channelCount, messagesPerChannel: messagesPerChannel)
  else { return false }
  return capacity >= required
}
