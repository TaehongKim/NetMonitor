import Darwin
import Foundation
import NetMonitorCore

guard geteuid() == 0 else {
    fputs("NetMonitorHelper must be launched as root by launchd.\n", stderr)
    exit(1)
}
if CommandLine.arguments.count == 2 && CommandLine.arguments[1] == "--uninstall-check" {
    do {
        let directory = try ProtectedDirectory(path: "/Library/Application Support/NetMonitor/state")
        try directory.withExclusiveLock {
            try RemovalGuard.check(main: ProtectedMainInterfaceStateStore(directory: directory),
                                   journal: ProtectedRouteJournalStore(directory: directory),
                                   rules: ProtectedRuleRouteStateStore(directory: directory))
        }
        print("No managed routes or pinned main interface remain.")
        exit(0)
    } catch { fputs("Removal blocked: \(error.localizedDescription)\n", stderr); exit(1) }
}
guard CommandLine.arguments.count == 1 else { fputs("Unknown helper argument.\n", stderr); exit(2) }
let scheduler = SyncScheduler { completion in
    DispatchQueue.global(qos: .utility).async {
        do {
            let report = try HelperAutomaticSync.perform()
            let c = report.counts ?? RouteSync.Counts()
            fputs("Automatic sync completed: \(report.ruleCount) rule(s); added \(c.added), changed \(c.changed), removed \(c.removed), restored \(c.restored).\n", stderr)
            for warning in report.warnings { fputs("Automatic sync warning: \(warning)\n", stderr) }
        } catch { fputs("Automatic sync skipped: \(error.localizedDescription)\n", stderr) }
        completion()
    }
}
let triggers = NetworkSyncTriggers(scheduler: scheduler)
do { try triggers.start() }
catch { fputs("Network notifications unavailable: \(error.localizedDescription)\n", stderr); scheduler.start() }
let delegate = HelperListener(onWake: { triggers.woke() })
let listener = NSXPCListener(machServiceName: HelperIdentity.machService)
listener.delegate = delegate
listener.resume()
RunLoop.current.run()
