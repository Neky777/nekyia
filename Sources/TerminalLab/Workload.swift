import Darwin
import Foundation

/// This code runs in a disposable PTY, never inside a user's shell.
enum Workload {
    static let osc = 7779
    static let frames = 240
    static let frequency = 60
    static let probes = 100
    static let period: Double = 0.04
    static let historySize = 100_000
    static let pasteSize = 256 * 1024
    static let begin: UInt8 = 1
    static let esc = "\u{1B}["
    static let reset = "\(esc)0m"
    static let lines = [
        "Сборка · готово", "╰─ UI / focus ✓", "東京 · test 👋", "− old → + new",
        "café · e\u{301} · Ж", "⌘ вкладка 02", "git diff --stat", "→ текст · 🧑‍💻"
    ]
    static func color(_ rgb: String, _ text: String) -> String {
        "\(esc)38;2;\(rgb)m\(text)\(reset)"
    }
    static func signal(_ text: String) -> String {
        "\u{1b}]\(osc);\(text)\u{1b}\\"
    }
    static func row(_ i: Int) -> String {
        let palette = ["132;208;255", "124;215;172", "239;186;120", "204;181;255"]
        let number = String(i + 1)
        let prefix = String(repeating: "0", count: max(0, 4 - number.count)) + number
        return color("138;147;158", prefix) + "  " + color(palette[i % 4], lines[i % lines.count]) + "\r\n"
    }
    static func packet(_ i: Int) -> String {
        row(i * 2) + row(i * 2 + 1)
    }
    static func tail(_ slot: Int) -> String { "OK-\(slot)-\(frames)" }
    static func probe(_ i: Int) -> UInt8 { UInt8(i + 32) } // 0...99 -> 32...131
    static func pasteByte(_ i: Int) -> UInt8 { UInt8(65 + i % 23) }
    static func paste() -> [UInt8] { (0..<pasteSize).map(pasteByte) }

    static var now: Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    static func printBytes(_ text: String) {
        let data = Array(text.utf8)
        data.withUnsafeBytes { buffer in
            var n = 0
            while n < buffer.count {
                let count = Darwin.write(STDOUT_FILENO, buffer.baseAddress!.advanced(by: n), buffer.count - n)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { exit(1) }
                n += count
            }
        }
    }
    static func stream(history: Bool) {
        if history {
            for base in stride(from: 0, to: historySize, by: 250) {
                printBytes((base..<(base + 250)).map(row).joined())
            }
        } else {
            let start = now
            for i in 0..<frames {
                let wait = start + Double(i) / Double(frequency) - now
                if wait > 0 { usleep(useconds_t(wait * 1e6)) }
                printBytes(packet(i))
            }
        }
    }
    static func run(slot: Int, slow: Bool) -> Never {
        var raw = termios()
        guard tcgetattr(0, &raw) == 0 else { exit(64) }
        cfmakeraw(&raw)
        guard tcsetattr(0, TCSANOW, &raw) == 0 else { exit(65) }
        var input = [UInt8](repeating: 0, count: 1024)
        func receive(_ limit: Int) -> Int {
            while true {
                let n = Darwin.read(0, &input, limit)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { exit(0) }
                return n
            }
        }
        printBytes("\(esc)?25l" + packet(0) + signal("ready"))
        repeat { _ = receive(1) } while input[0] != begin
        if slow {
            // Deliberately fill the kernel buffer, then verify every byte in order.
            usleep(750_000)
            var readCount = 0
            while readCount < pasteSize {
                let n = receive(min(1024, pasteSize - readCount))
                for j in 0..<n where input[j] != pasteByte(readCount + j) {
                    printBytes(signal("mismatch"))
                    exit(66)
                }
                readCount += n
                if readCount % 8192 == 0 {
                    printBytes("\r\(readCount / 1024) / 256 KiB")
                }
                usleep(8_000)
            }
            printBytes("\r\n" + color("124;215;172", "✓ \(readCount) байт") + "\r\n")
        } else {
            var frame = 0
            var received = 0
            let start = now
            while frame < frames || (slot == 0 && received < probes) {
                let wait = frame < frames ? start + Double(frame) / Double(frequency) - now : 0.05
                if wait <= 0 {
                    printBytes(packet(frame))
                    frame += 1
                    continue
                }
                var fd = pollfd(fd: 0, events: Int16(POLLIN), revents: 0)
                let status = poll(&fd, 1, Int32(ceil(wait * 1000)))
                if status < 0 && errno == EINTR { continue }
                if status < 0 || fd.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { exit(1) }
                if status > 0 {
                    let count = receive(1024)
                    for byte in input.prefix(count) {
                        guard slot == 0, received < probes, byte == probe(received) else {
                            printBytes(signal("mismatch"))
                            exit(67)
                        }
                        printBytes("\r\(esc)2K› \(received + 1)\r\n" + signal("echo-\(received)"))
                        received += 1
                    }
                }
            }
        }
        printBytes("\r\n" + color("124;215;172", tail(slot)) + signal("done"))
        // Leave the PTY open so the owner can inspect the final grid.
        _ = receive(1)
        exit(0)
    }
}
