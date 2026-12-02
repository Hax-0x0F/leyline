import Foundation
import P16Kit

// Prototype 16 test app. Commands:
//   p16 hooks <server dir>              headless tests of Leyline's hooks, both candidates
//   p16 bench <candidate> <workload>    feed a synthetic workload, print time, CPU and memory
//   p16 app [--selftest|--snapshot <dir>] [--server <dir>]  window with both terminals
let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "hooks":
    let report = Report()
    print("libghostty-vt \(GhosttyCore.version), SwiftTerm 1.21.0")
    Hooks.run(serverDir: args.count > 2 ? args[2] : "server", report: report)
    exit(report.failures == 0 ? 0 : 1)
case "bench":
    guard args.count > 3 else {
        print("usage: p16 bench ghostty|swiftterm logs|long|fullscreen|all [MB]")
        exit(2)
    }
    Bench.run(candidate: args[2], workload: args[3], megabytes: args.count > 4 ? Int(args[4]) ?? 200 : 200)
case "app":
    runApp(Array(args.dropFirst(2)))
default:
    print("usage: p16 hooks <server dir> | bench <candidate> <workload> [MB] | app [--selftest|--snapshot <dir>]")
    exit(2)
}
