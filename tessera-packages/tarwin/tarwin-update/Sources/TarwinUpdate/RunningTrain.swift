import TarwinBoot

// Tarwin §33.1 and §33.4: the train this build is and what its kernel
// accepts from the one before it. `runningTrainWindow` is generated from
// `TARWIN-CHANGES.md` when this module is built (`Plugins/RunningTrain`,
// UP-039).

/// The train this build is: the newest one `TARWIN-CHANGES.md` recorded
/// when it was built (§33.1).
public var runningTrain: TarwinTrainVersion { runningTrainWindow.current }

/// Decide from the first eight bytes of the boot information block this
/// kernel was entered with whether it may use the block: one from `tarboot`
/// or from a kernel of the 52 trains ending at this build's train (§33.4).
public func admitRunningBootBlock(header: UnsafeRawBufferPointer) -> BootBlockAdmission {
  admitBootBlock(header: header, window: runningTrainWindow)
}
