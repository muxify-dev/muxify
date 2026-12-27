/// The first Terminal can draw in place. A later Window draws behind the old one until the deadline.
public enum PaneSwitch {
    case initial, staging, revealed, live, cancelled

    public var waiting: Bool { self == .initial || self == .staging }
}

public enum PaneState: Equatable {
    case loading, lastPicture(Reason), live
    public enum Reason { case linkDown, lateRead, newSize }
}
