import Foundation
import NetMonitorCore

let command = CommandLine.arguments.dropFirst().first
if command == "helper-sync" {
    let done = DispatchSemaphore(value: 0)
    var failed = false
    HelperClient.loadRules { result in
        switch result {
        case .failure(let error): fputs("\(error.localizedDescription)\n", stderr); failed = true; done.signal()
        case .success(let snapshot):
            HelperClient.syncRules(expectedRevision: snapshot.revision) { result in
                switch result {
                case .success(let report): print("Synchronized \(report.ruleCount) rules; planned changes: \(report.plannedChanges)")
                case .failure(let error): fputs("\(error.localizedDescription)\n", stderr); failed = true
                }
                done.signal()
            }
        }
    }
    done.wait()
    exit(failed ? 1 : 0)
}
if command == "helper-rules" {
    let done = DispatchSemaphore(value: 0)
    var failed = false
    HelperClient.loadRules { result in
        switch result {
        case .success(let snapshot):
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do { print(String(decoding: try encoder.encode(snapshot.rules), as: UTF8.self)) }
            catch { fputs("\(error.localizedDescription)\n", stderr); failed = true }
        case .failure(let error): fputs("\(error.localizedDescription)\n", stderr); failed = true
        }
        done.signal()
    }
    done.wait()
    exit(failed ? 1 : 0)
}
if command == "main-preview" {
    let args = Array(CommandLine.arguments.dropFirst(2))
    guard args.count == 1 else { fputs("Usage: nmroute main-preview HARDWARE-MAC\n", stderr); exit(2) }
    do {
        let services = try NetworkServiceOrder.read()
        let selection = try MainInterfaceSelector.select(mac: args[0], adapters: AdapterDiscovery.list(), services: services)
        let names = Dictionary(uniqueKeysWithValues: services.map { ($0.id, $0.name) })
        print("Main: \(selection.service.name) (\(selection.adapter.bsdName))")
        for (index, id) in selection.desiredOrder.enumerated() { print("\(index + 1). \(names[id] ?? id)") }
        print("Preview only; service order was not changed.")
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    exit(0)
}
if command == "helper-status" {
    guard CommandLine.arguments.count == 2 else { fputs("Usage: nmroute helper-status\n", stderr); exit(2) }
    let done = DispatchSemaphore(value: 0)
    var failed = false
    HelperClient.status { result in
        switch result {
        case .success(let message): print(message)
        case .failure(let error): fputs("Helper unavailable: \(error.localizedDescription)\n", stderr); failed = true
        }
        done.signal()
    }
    done.wait()
    exit(failed ? 1 : 0)
}
if command == "services" {
    guard CommandLine.arguments.count == 2 else { fputs("Usage: nmroute services\n", stderr); exit(2) }
    do {
        for service in try NetworkServiceOrder.read() {
            print("\(service.id)\t\(service.name)\t\(service.bsdName ?? "-")\t\(service.enabled ? "enabled" : "disabled")")
        }
    } catch { fputs("Could not read service order: \(error)\n", stderr); exit(1) }
    exit(0)
}
if command == "route" {
    let args = Array(CommandLine.arguments.dropFirst(2))
    guard args.count == 1 else { fputs("Usage: nmroute route IPV4\n", stderr); exit(2) }
    do {
        let route = try RouteInspection.lookup(args[0])
        print("destination=\(route.destination) interface=\(route.interface) gateway=\(route.gateway ?? "-") exact-host=\(route.isExactHost)")
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    exit(0)
}
if command == "sync" {
    let arguments = Array(CommandLine.arguments.dropFirst(2))
    guard arguments.contains("--dry-run"), let configIndex = arguments.firstIndex(of: "--config"),
          configIndex + 1 < arguments.count else {
        fputs("Usage: nmroute sync --dry-run --config FILE [--state FILE]\n", stderr); exit(2)
    }
    let stateIndex = arguments.firstIndex(of: "--state")
    guard stateIndex == nil || stateIndex! + 1 < arguments.count else {
        fputs("Missing state file\n", stderr); exit(2)
    }
    let expectedCount = stateIndex == nil ? 3 : 5
    guard arguments.count == expectedCount, Set(arguments.filter { $0.hasPrefix("--") }).count == (stateIndex == nil ? 2 : 3) else {
        fputs("Invalid sync arguments\n", stderr); exit(2)
    }
    do {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[configIndex + 1])))
        let previous: [String: [String: ManagedRoute]]
        if let stateIndex = stateIndex {
            previous = try JSONDecoder().decode([String: [String: ManagedRoute]].self, from: Data(contentsOf: URL(fileURLWithPath: arguments[stateIndex + 1])))
        } else {
            previous = [:]
            fputs("No state supplied: managed routes to remove cannot be determined.\n", stderr)
        }
        let interfaces = AdapterDiscovery.list().map { adapter in
            RouteInterface(name: adapter.bsdName, alias: adapter.serviceName ?? adapter.displayName,
                           mac: adapter.macAddress ?? "", gateway: adapter.gateway ?? "",
                           connected: adapter.isUp && !adapter.ipv4Addresses.isEmpty)
        }
        var resolved: [String: [String]] = [:]
        for rule in rules {
            let target = DNSLookup.normalize(rule.target).lowercased()
            do { resolved[target] = try DNSLookup.resolve(target, server: rule.dns).addresses }
            catch { fputs("Lookup failed for \(target): \(error.localizedDescription)\n", stderr) }
        }
        let plan = RoutePlanner.plan(rules: rules, interfaces: interfaces, resolved: resolved, previous: previous)
        for action in plan.actions {
            switch action {
            case .set(let ip, let route): print("SET \(ip)/32 via \(route.gateway) dev \(route.interface)")
            case .delete(let ip, let route): print("DELETE \(ip)/32 via \(route.gateway) dev \(route.interface)")
            }
        }
        for warning in plan.warnings { fputs("Warning: \(warning)\n", stderr) }
        print("Dry run: \(plan.actions.count) change(s); no routes or state were modified.")
        exit(plan.warnings.isEmpty ? 0 : 1)
    } catch { fputs("Could not plan routes: \(error.localizedDescription)\n", stderr); exit(1) }
}
if command == "lookup" {
    let arguments = Array(CommandLine.arguments.dropFirst(2))
    guard arguments.count == 1 || (arguments.count == 3 && arguments[1] == "--dns") else {
        fputs("Usage: nmroute lookup DOMAIN [--dns IPV4]\n", stderr); exit(2)
    }
    do {
        let result = try DNSLookup.resolve(arguments[0], server: arguments.count == 3 ? arguments[2] : nil)
        for address in result.addresses { print(address) }
        print(String(format: "%.1f ms", result.milliseconds))
    } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    exit(0)
}
if command == "throughput" {
    var tracker = ThroughputTracker()
    while true {
        do {
            let values = tracker.update(try InterfaceCounterReader.read(), at: ProcessInfo.processInfo.systemUptime)
            for name in values.keys.sorted() {
                let sample = values[name]!
                print("\(name)\t↓ \(Int(sample.receivedPerSecond)) B/s\t↑ \(Int(sample.sentPerSecond)) B/s")
            }
            fflush(stdout)
            sleep(1)
        } catch {
            fputs("Could not read interface counters: \(error)\n", stderr)
            exit(1)
        }
    }
}
guard command == "adapters" else {
    print("Usage: nmroute adapters | services | main-preview MAC | helper-status | throughput | route IPV4 | lookup DOMAIN [--dns IPV4] | sync --dry-run --config FILE [--state FILE]")
    exit(CommandLine.arguments.count == 1 ? 0 : 2)
}
for adapter in AdapterDiscovery.list() {
    let usb = adapter.isUSB.map { $0 ? "usb" : "not-usb" } ?? "usb-unknown"
    print("\(adapter.bsdName)\t\(adapter.displayName)\tservice=\(adapter.serviceName ?? "-")\tmac=\(adapter.macAddress ?? "-")\tipv4=\(adapter.ipv4Addresses.joined(separator: ","))\tgateway=\(adapter.gateway ?? "-")\t\(adapter.isUp ? "up" : "down")\t\(adapter.kind.rawValue)\t\(adapter.isVirtual ? "virtual" : "physical")\t\(usb)")
}
