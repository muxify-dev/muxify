import AppKit
import XCTest
@testable import MuxifyCore
import MuxifyTestSupport

final class TerminalAttachmentsTests: XCTestCase {
    func testTIFFClipboardBecomesPNGAndTextClipboardStaysText() throws {
        let root = try TestDirectory()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("ordinary paste", forType: .string)
        XCTAssertNil(try TerminalAttachments.capture(board, in: root.url))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        board.clearContents()
        board.setData(try XCTUnwrap(bitmap.tiffRepresentation), forType: .tiff)
        let captured = try XCTUnwrap(TerminalAttachments.capture(board, in: root.url))
        guard case .file(let file) = captured.items.first else { return XCTFail("No image") }
        XCTAssertEqual(file.pathExtension, "png")
        let data = try Data(contentsOf: file)
        XCTAssertEqual(Array(data.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertEqual(NSBitmapImageRep(data: data)?.pixelsWide, 2)
    }

    func testFileURLsWinOverPreviewImagesAndAreSnapshottedBeforeUpload() throws {
        let root = try TestDirectory()
        let source = root.url.appendingPathComponent("Screenshot ' ; $().png")
        let bytes = Data((0..<10000).map { UInt8($0 % 256) })
        try bytes.write(to: source)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setString(source.absoluteString, forType: .fileURL)
        item.setData(Data("preview".utf8), forType: .png)
        let text = NSPasteboardItem()
        text.setString("caption", forType: .string)
        board.writeObjects([item, text])
        let captured = try XCTUnwrap(TerminalAttachments.capture(board, in: root.url))
        try FileManager.default.removeItem(at: source)
        guard case .file(let file) = captured.items.first else { return XCTFail("No file") }
        XCTAssertEqual(file.lastPathComponent, source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        guard case .text("caption") = captured.items.last else { return XCTFail("Lost caption") }
        captured.removeLocalCopy()
        XCTAssertFalse(FileManager.default.fileExists(atPath: captured.directory.path))
    }

    func testUploadStreamsBinaryAndPreservesFilenameInPrivateRemoteDirectory() throws {
        let root = try TestDirectory()
        let source = root.url.appendingPathComponent("source")
        let bytes = Data((0..<2_000_000).map { UInt8($0 % 256) })
        try bytes.write(to: source)
        let name = "Screenshot ' ; $(touch unwanted)\n😃.png"
        let result = try CommandRunner().run(CommandInvocation(executable: "/bin/sh",
            arguments: ["-c", TerminalAttachments.uploadScript, "muxify", name]),
            environment: ["PATH": "/usr/bin:/bin", "TMPDIR": root.url.path], inputFile: source)
        let destination = URL(fileURLWithPath: result)
        XCTAssertTrue(result.hasPrefix(root.url.path + "/muxify-paste."))
        XCTAssertEqual(destination.lastPathComponent, name)
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().appendingPathComponent(".upload").path))
        let permissions = try FileManager.default.attributesOfItem(atPath: destination.deletingLastPathComponent().path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o700)
    }

    func testUploadFailureDoesNotPublishAPathOrLeaveAPartialFile() throws {
        let root = try TestDirectory()
        let bin = root.url.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let cat = bin.appendingPathComponent("cat")
        try "#!/bin/sh\nprintf partial\nexit 1\n".write(to: cat, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cat.path)
        XCTAssertThrowsError(try CommandRunner().run(CommandInvocation(executable: "/bin/sh",
            arguments: ["-c", TerminalAttachments.uploadScript, "muxify", "image.png"]),
            environment: ["PATH": bin.path + ":/usr/bin:/bin", "TMPDIR": root.url.path]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.url.path), ["bin"])
    }

    func testSSHUploadPastesIntoCapturedPaneAfterClientSwitches() throws {
        let host = try TestRemoteHost()
        defer { withExtendedLifetime(host) {} }
        let root = host.root
        let fm = FileManager.default
        let started = root.url.appendingPathComponent("upload-started")
        let hold = root.url.appendingPathComponent("upload-hold")
        try Data().write(to: hold)
        let ssh = host.bin.appendingPathComponent("ssh")
        try """
        #!/bin/bash
        unset TMUX TMUX_PANE
        export TMUX_TMPDIR=\(Tmux.shellQuote(root.url.path)) TMPDIR=\(Tmux.shellQuote(root.url.path))
        export PATH=\(Tmux.shellQuote(host.bin.path + ":/usr/bin:/bin"))
        for arg do command=$arg; done
        if [[ "$command" == *'folder=$(mktemp'* ]]; then
            touch \(Tmux.shellQuote(started.path))
            while [ -f \(Tmux.shellQuote(hold.path)) ]; do sleep 0.02; done
        fi
        exec /bin/sh -c "$command"

        """.write(to: ssh, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        let output = root.url.appendingPathComponent("input")
        let ready = root.url.appendingPathComponent("ready")
        let command = "stty raw -echo; printf '\\033[?2004h'; touch " + Tmux.shellQuote(ready.path)
            + "; exec cat > " + Tmux.shellQuote(output.path)
        let pane = try host.raw(["new-session", "-d", "-s", "paste", "-P", "-F", "#{pane_id}", command])
            .trimmingCharacters(in: .newlines)
        let terminal = Process()
        terminal.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        terminal.arguments = ["-q", "/dev/null", host.shim.path, "attach-session", "-t", "paste"]
        terminal.environment = host.environment
        let input = Pipe()
        terminal.standardInput = input
        terminal.standardOutput = FileHandle.nullDevice
        terminal.standardError = FileHandle.nullDevice
        try terminal.run()
        defer {
            host.stop(terminal)
            withExtendedLifetime(input) {}
        }
        var client: [String] = []
        guard eventually("the Terminal's Client did not attach", until: {
            client = ((try? host.raw(["list-clients", "-F", "#{client_tty}|#{client_pid}"])) ?? "")
                .trimmingCharacters(in: .newlines).components(separatedBy: "|")
            return client.count == 2 && !client[0].isEmpty && fm.fileExists(atPath: ready.path)
        }) else { return }
        let connection = try TmuxConnection(environment: RemoteEnvironment(name: "fixture", host: "unused", username: "unused"),
                                            sshExecutable: ssh.path)
        let remote = try XCTUnwrap(connection.remote)
        defer { connection.retire(); connection.cleanup() }
        _ = try host.raw(["set-option", "-sq", remote.markerOption,
                          [client[1], client[0], root.url.path, "fixture", "remote"].joined(separator: Tmux.separator)])
        // A dropped file with a name that a shell would read as code, which is gone before the upload starts.
        let source = root.url.appendingPathComponent("Screenshot ' ; $(oops).png")
        let bytes = Data((0..<10000).map { UInt8($0 % 256) })
        try bytes.write(to: source)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.writeObjects([source as NSURL])
        let attachments = try XCTUnwrap(TerminalAttachments.capture(board, in: root.url))
        try fm.removeItem(at: source)
        let finished = expectation(description: "attachment pasted")
        connection.pasteAttachments(attachments, client: client[0]) { result in
            switch result {
            case .success(let target): XCTAssertEqual(target, pane)
            case .failure(let error): XCTFail("Paste failed: \(error)")
            }
            finished.fulfill()
        }
        guard eventually("the paste did not start", until: { fm.fileExists(atPath: started.path) }) else { return }
        _ = try host.raw(["new-window", "-t", "paste:", "sleep 60"])
        XCTAssertNotEqual(try host.raw(["display-message", "-p", "-c", client[0], "#{pane_id}"]).trimmingCharacters(in: .newlines), pane)
        try fm.removeItem(at: hold)
        wait(for: [finished], timeout: 10)
        var pasted = ""
        guard eventually("the pasted path did not reach the Pane", until: {
            pasted = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
            return pasted.hasSuffix("\u{1b}[201~")
        }) else { return }
        XCTAssertTrue(pasted.hasPrefix("\u{1b}[200~"))
        // The shell that gets the paste reads one word: the uploaded file's path, with the dropped file's name.
        let words = try CommandRunner().run(CommandInvocation(executable: "/bin/sh",
            arguments: ["-c", "eval \"set -- $1\"; printf '%s\\n' \"$#\" \"$1\"", "sh", String(pasted.dropFirst(6).dropLast(6))]),
            environment: ["PATH": "/usr/bin:/bin"]).components(separatedBy: "\n")
        XCTAssertEqual(words.first, "1", pasted)
        let path = words.count > 1 ? words[1] : ""
        XCTAssertTrue(path.hasPrefix(root.url.path + "/muxify-paste."), pasted)
        XCTAssertEqual(URL(fileURLWithPath: path).lastPathComponent, source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), bytes)
        XCTAssertFalse(fm.fileExists(atPath: attachments.directory.path))
    }
}
