import Foundation

/// Takes the titles that a program sets with `ESC k <title> ESC \` out of a Pane's bytes. tmux shows nothing of such
/// a title but gives it raw to a control client, and Ghostty does not know the sequence, so it would print the title.
struct ProgramTitle {
    private enum State { case text, escape, title }
    private var state = State.text

    /// `bytes` without its titles. A title can start in one call and end in a later one. The `ESC` before the `k` stays:
    /// the byte that ends a title ends that sequence in the terminal too.
    mutating func removed(from bytes: Data) -> Data {
        if state == .text, !bytes.contains(0x1b) { return bytes }
        var kept: [UInt8] = []
        kept.reserveCapacity(bytes.count)
        for byte in bytes {
            switch (state, byte) {
            case (_, 0x1b): state = .escape
            case (.escape, UInt8(ascii: "k")):
                state = .title
                continue
            // tmux ends a title at CAN, SUB and any escape sequence, and also after 5 seconds, which this does not.
            case (.title, 0x18), (.title, 0x1a), (.escape, _): state = .text
            case (.title, _): continue
            case (.text, _): break
            }
            kept.append(byte)
        }
        return Data(kept)
    }
}
