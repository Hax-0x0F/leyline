// The second and third launches: what a store keeps between launches, and
// removing the stores.
import WebKit

extension Runner {
    func phasePersist() async {
        await lab.resetRoutes()
        let m = await lab.mark()
        let ta = tab(resA)
        let va = await panel(ta)
        let ev = await lab.events(since: m)
        let hits = http(ev, server: "dev-a", path: "/cached.js").count
        results.check("P1", "store", "After a restart, A's store still has its cookies, localStorage and disk cache",
                      va.cookies.contains("sid_A=") && va.ls == "A" && hits == 0,
                      "\(va.line); requests for cached.js: \(hits)")
        close(ta)
        let tb = tab(resB)
        let vb = await panel(tb)
        results.check("P2", "store", "After a restart, B's store has its own data and none of A's",
                      vb.cookies.contains("sid_B=") && !vb.cookies.contains("sid_A") && vb.ls == "B", vb.line)
        close(tb)
        let tx = tab(like(resA, store: IDs.shared, name: "Shared 2"))
        let vx = await panel(tx)
        let to = tab(like(resA, store: IDs.own, name: "Own 3"))
        let vo = await panel(to)
        results.check("X2", "store", "After a restart, the shared store still serves both resources, and the own store stays apart",
                      vx.cookies.contains("sid_A=") && vo.cookies.contains("sid_A=") && vx.cookies != vo.cookies,
                      "shared: [\(vx.cookies)]; own: [\(vo.cookies)]")
        close(tx)
        close(to)
        let tbasic = tab(resA)
        _ = await basicPage(tbasic)
        results.record("B10", "basic", "Basic login after a restart, in the same store", .info,
                       "challenges: \(tbasic.basicChallenges) "
                           + (tbasic.basicChallenges == 0 ? "(WebKit kept it on disk)" : "(asked again: forSession is not kept)"))
        close(tbasic)
        await spacesAfterRestart()
        let ids = await Runner.storeIDs()
        results.record("P3", "store", "Stores that WebKit lists after the restart", .info,
                       ids.map { "…" + $0.uuidString.suffix(4) }.sorted().joined(separator: ", "))
    }

    func phaseCleanup() async {
        let before = await Runner.storeIDs().filter { IDs.all.contains($0) }
        let errors = await removeStores()
        let after = await Runner.storeIDs().filter { IDs.all.contains($0) }
        results.check("Z1", "store", "remove(forIdentifier:) removes every store of this app",
                      errors.isEmpty && after.isEmpty,
                      "before: \(before.count), after: \(after.count); errors: \(errors)")
    }
}
