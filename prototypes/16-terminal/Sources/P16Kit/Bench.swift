import Darwin
import Foundation

/// Synthetic output and a headless speed test: parse only, no drawing.
public enum Bench {
    /// Deterministic synthetic workloads, about `megabytes` each.
    public static func workload(_ kind: String, megabytes: Int) -> [UInt8] {
        let target = megabytes * 1_000_000
        var out: [UInt8] = []
        out.reserveCapacity(target + 100_000)
        var n = 0
        switch kind {
        case "logs":
            // Log lines with timestamps, some colours and some UTF-8.
            while out.count < target {
                let colour = n % 4 == 0 ? "\u{1B}[31m" : (n % 7 == 0 ? "\u{1B}[1;32m" : "")
                let reset = colour.isEmpty ? "" : "\u{1B}[0m"
                let line = "2026-12-02T10:\(String(format: "%02d:%02d.%03d", (n / 60) % 60, n % 60, n % 1000))Z \(colour)INFO\(reset) [worker-\(n % 32)] request id=\(n) status=200 latency=\(n % 97)ms path=/api/v1/items/\(n * 7) zażółć\r\n"
                out += Array(line.utf8)
                n += 1
            }
        case "long":
            // Lines of 1 MB with no line break, then a newline.
            let chunk = Array(String(repeating: "abcdefghij漢字0123456789", count: 4096).utf8)
            while out.count < target {
                var line = 0
                while line < 1_000_000 {
                    out += chunk
                    line += chunk.count
                }
                out += [0x0D, 0x0A]
            }
        case "fullscreen":
            // Full-screen frames of 200x50 with cursor moves and colours, as
            // a program such as top or a text editor redraws.
            while out.count < target {
                var frame = "\u{1B}[H"
                for row in 0..<50 {
                    frame += "\u{1B}[\(row + 1);1H\u{1B}[38;5;\((row + n) % 256)m"
                    frame += String(repeating: Character(UnicodeScalar(UInt8(65 + (row + n) % 26))), count: 199)
                }
                frame += "\u{1B}[0m"
                out += Array(frame.utf8)
                n += 1
            }
        default:
            fatalError("unknown workload \(kind)")
        }
        return out
    }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    static func peakRSS() -> Int {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return usage.ru_maxrss  // bytes on macOS
    }

    public static func run(candidate: String, workload kind: String, megabytes: Int, scrollbackLines: Int = 10_000) {
        let kinds = kind == "all" ? ["logs", "long", "fullscreen"] : [kind]
        for kind in kinds {
            let data = workload(kind, megabytes: megabytes)
            let baseRSS = peakRSS()
            let core: TerminalCore = candidate == "ghostty"
                ? GhosttyCore(cols: 200, rows: 50, scrollbackLines: scrollbackLines)
                : SwiftTermCore(cols: 200, rows: 50, scrollback: scrollbackLines)
            let cpu0 = cpuSeconds()
            let start = Date()
            var offset = 0
            var slowest = 0.0
            while offset < data.count {
                let end = min(offset + 65_536, data.count)
                let t0 = Date()
                core.feed(Array(data[offset..<end]))
                slowest = max(slowest, Date().timeIntervalSince(t0))
                offset = end
            }
            let wall = Date().timeIntervalSince(start)
            let cpu = cpuSeconds() - cpu0
            let mb = Double(data.count) / 1e6
            print(String(format: "bench %@ %@ %.0f MB: %.2f s wall, %.2f s CPU, %.1f MB/s, slowest 64 KiB chunk %.1f ms, peak RSS %.0f MB (before %.0f MB), scrollback %d lines, total rows %d",
                core.name, kind, mb, wall, cpu, mb / wall, slowest * 1000, Double(peakRSS()) / 1e6, Double(baseRSS) / 1e6, scrollbackLines, core.totalRows))
            fflush(stdout)
        }
    }
}
