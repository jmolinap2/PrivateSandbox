/// [decoy] means the decoy PIN was used: an empty look-alike vault is shown
/// and nothing of the real one is opened.
enum LockState { checking, needsSetup, locked, unlocked, decoy }
