import AppKit
import NetMonitorCore
import SwiftUI
import UniformTypeIdentifiers

struct RulesView: View {
    @ObservedObject var monitor: Monitor
    @State private var rules: [RouteRule] = []
    @State private var selected = Set<Int>()
    @State private var target = ""
    @State private var dns = ""
    @State private var adapter = ""
    @State private var priority: [String] = []
    @State private var useFallback = false
    @State private var dirty = false
    @AppStorage("rules.firstRecordOnly") private var firstOnly = false
    @State private var message: String?
    @State private var lookingUp = false
    @State private var lookupGeneration = UUID()
    @State private var previewing = false
    @State private var previewText = ""
    @State private var showPreview = false
    @State private var serverRevision: String?
    @State private var serverRules: [RouteRule]?
    @State private var serverBusy = false
    @State private var draftReady = false
    @State private var draftAvailable = false
    private var draftURL: URL { monitor.settingsStore.url.deletingLastPathComponent().appendingPathComponent("rules-draft.json") }
    private func t(_ key: String) -> String { localized(key) }
    // 어댑터를 하나만 고르고 우선순위 목록은 비워 둔 경우, 고른 어댑터 하나를 그대로 쓴다 ("Add adapter"는 여러 개를 순서대로 둘 때만 필요)
    private var effectivePriority: [String] {
        if useFallback { return priority.isEmpty && !adapter.isEmpty ? [adapter] : priority }
        return adapter.isEmpty ? [] : [adapter]
    }
    private var selectedAdapters: [RuleAdapter] {
        effectivePriority.compactMap { name in
            guard let found = monitor.allAdapters.first(where: { $0.bsdName == name }) else { return nil }
            return RuleAdapter(alias: found.serviceName ?? found.displayName, mac: found.macAddress)
        }
    }
    private var hasValidPriority: Bool { !effectivePriority.isEmpty && effectivePriority.count == selectedAdapters.count }
    private var selectedTargets: [String] { selected.sorted().filter { rules.indices.contains($0) }.map { rules[$0].target } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Save and apply rules to update network routes.")).foregroundStyle(.secondary)
            HStack {
                Button(t("Import from file"), action: openRules)
                Button(t("Export to file"), action: saveRules)
                Button(t("Preview routes"), action: previewRoutes).disabled(previewing || rules.isEmpty)
                Spacer()
            }
            HStack {
                Button(t("Save and apply rules"), action: saveHelperRules).disabled(serverRevision == nil)
                if serverRevision == nil { Button(t("Retry connection"), action: refreshStoredRules) }
                Text(t("Saving applies routes immediately.")).foregroundStyle(.secondary)
            }
            List {
                ForEach(rules.indices, id: \.self) { index in
                    HStack {
                        Toggle("", isOn: Binding(get: { selected.contains(index) }, set: { value in
                            if value { selected.insert(index) } else { selected.remove(index) }
                        })).labelsHidden()
                        Text(rules[index].target).frame(minWidth: 140, alignment: .leading)
                        Text(rules[index].aliases.joined(separator: " → ")).frame(minWidth: 150, alignment: .leading)
                        Text(rules[index].dns ?? t("System DNS")).foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            HStack {
                TextField(t("Domain or IPv4"), text: $target)
                TextField(t("DNS (optional)"), text: $dns).frame(width: 160)
                Button(t("Lookup"), action: lookup).disabled(lookingUp || target.isEmpty)
            }
            HStack {
                Picker(t("Adapter"), selection: $adapter) {
                    Text(t("Select adapter")).tag("")
                    ForEach(monitor.allAdapters.filter { !$0.isVirtual && $0.macAddress != nil && $0.macAddress?.caseInsensitiveCompare(monitor.mainState?.preference.mac ?? "") != .orderedSame }) { item in
                        Text(item.displayName).tag(item.bsdName)
                    }
                }.frame(width: 260)
                Toggle(t("Fallback adapters"), isOn: $useFallback)
                    .onChange(of: useFallback) { _, on in if !on { priority = [] } }
                if useFallback {
                    Button(t("Add adapter")) { if !priority.contains(adapter) { priority.append(adapter) } }
                        .disabled(adapter.isEmpty || priority.contains(adapter))
                }
                Toggle(t("First record only"), isOn: $firstOnly)
                Spacer()
                Button(t("Add"), action: addRule).disabled(!hasValidPriority || target.isEmpty)
            }
            if useFallback && !priority.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(Array(priority.enumerated()), id: \.element) { index, name in
                            HStack(spacing: 3) {
                                Text("\(index + 1). " + (monitor.allAdapters.first { $0.bsdName == name }?.displayName ?? name))
                                Button("←") { priority.swapAt(index, index - 1) }.disabled(index == 0)
                                Button("→") { priority.swapAt(index, index + 1) }.disabled(index == priority.count - 1)
                                Button("×") { priority.removeAll { $0 == name } }
                            }.padding(4)
                        }
                    }
                }.frame(height: 35)
            }
            HStack {
                Button(t("Delete selected"), action: deleteSelected).disabled(selected.isEmpty)
                Button(t("Change selected"), action: changeSelected).disabled(selected.isEmpty || !hasValidPriority)
                Spacer()
            }
            if let message = message { CopyableMessage(message: message) }
        }.padding().disabled(serverBusy || monitor.demo || !draftReady)
        .onAppear { initializeRules() }
        .onChange(of: rules) { _, updated in
            guard draftReady && !monitor.demo else { return }
            do {
                try FileManager.default.createDirectory(at: draftURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(updated).write(to: draftURL, options: .atomic)
                draftAvailable = true
            } catch { message = t("Could not save the rule draft.") + " " + error.localizedDescription }
        }
        .sheet(isPresented: $showPreview) {
            VStack(alignment: .leading, spacing: 12) {
                Text(t("Route preview")).font(.headline)
                Text(t("No managed state was supplied; removals cannot be determined.")).foregroundStyle(.secondary)
                ScrollView { Text(previewText).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                HStack { Spacer(); Button(t("Close")) { showPreview = false } }
            }.padding().frame(minWidth: 620, minHeight: 360)
        }
    }
    private func initializeRules() {
        guard !draftReady else { return }
        if monitor.demo { rules = DemoData.rules; draftReady = true; return }
        let exists = FileManager.default.fileExists(atPath: draftURL.path)
        if exists {
            do {
                rules = try JSONDecoder().decode([RouteRule].self, from: Data(contentsOf: draftURL))
                draftAvailable = true
                dirty = true
            } catch {
                message = t("Could not load the rule draft; the original file was preserved.") + " " + error.localizedDescription
                return
            }
        }
        draftReady = true
        refreshStoredRules()
    }
    private func refreshStoredRules() {
        serverBusy = true
        HelperClient.loadRules { result in
            DispatchQueue.main.async {
                serverBusy = false
                switch result {
                case .success(let snapshot):
                    serverRules = snapshot.rules; serverRevision = snapshot.revision
                    if !draftAvailable && !dirty { rules = snapshot.rules }
                    dirty = rules != snapshot.rules
                    if draftAvailable && dirty { message = t("Restored unsaved rule changes. Save and apply them when ready.") }
                    else { message = nil }
                case .failure(let error):
                    message = t("Cannot connect to the network service. Your rule changes are preserved.") + " " + error.localizedDescription
                }
            }
        }
    }
    private func confirmDiscard() -> Bool {
        if dirty {
            let alert = NSAlert()
            alert.messageText = t("Discard unsaved rule changes?")
            alert.informativeText = t("Loading other rules replaces the current draft.")
            alert.addButton(withTitle: t("Discard")); alert.addButton(withTitle: t("Cancel"))
            return alert.runModal() == .alertFirstButtonReturn
        }
        return true
    }
    private func openRules() {
        guard confirmDiscard() else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let loaded = try JSONDecoder().decode([RouteRule].self, from: Data(contentsOf: url))
            let keys = loaded.map { DNSLookup.normalize($0.target).lowercased() }
            guard !keys.contains(where: \.isEmpty), Set(keys).count == keys.count else { throw RuleEditing.Error.duplicateTarget }
            rules = loaded; selected = []; dirty = loaded != serverRules; message = t("Imported rules. Save and apply to update routes.")
        } catch { message = error.localizedDescription }
    }
    private func saveHelperRules() {
        guard let revision = serverRevision else { return }
        serverBusy = true
        HelperClient.replaceRules(rules, expectedRevision: revision) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let snapshot):
                    rules = snapshot.rules; serverRules = snapshot.rules; serverRevision = snapshot.revision
                    selected = []; dirty = false
                    syncRules(afterSave: true)
                case .failure(let error):
                    serverBusy = false; serverRevision = nil
                    message = t("Could not save rules. Retry the connection and apply again.") + " " + error.localizedDescription
                }
            }
        }
    }
    private func syncRules(afterSave: Bool = false) {
        guard let revision = serverRevision, serverRules == rules else { return }
        serverBusy = true
        message = t("Synchronizing routes…")
        HelperClient.syncRules(expectedRevision: revision) { result in
            DispatchQueue.main.async {
                serverBusy = false
                switch result {
                case .success(let report):
                    message = t("Synchronization completed. Planned changes:") + " \(report.plannedChanges)"
                case .failure(let error):
                    message = t(afterSave ? "Rules were saved, but route application failed; some routes may have changed." : "Synchronization failed; some routes may have changed.") + " " + error.localizedDescription
                }
            }
        }
    }
    private func saveRules() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "WifiRoute.config.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rules).write(to: url, options: .atomic)
            message = t("Exported rules. Network routes are unchanged.")
        } catch { message = error.localizedDescription }
    }
    private func addRule() {
        guard hasValidPriority else { return }
        do {
            rules = try RuleEditing.add(to: rules, target: target, adapters: selectedAdapters, dns: dns, allRecords: !firstOnly)
            target = ""; selected = []; dirty = true; message = nil
        } catch { message = error.localizedDescription }
    }
    private func deleteSelected() {
        do { rules = try RuleEditing.remove(from: rules, targets: selectedTargets); selected = []; dirty = true; message = nil }
        catch { message = error.localizedDescription }
    }
    private func changeSelected() {
        guard hasValidPriority else { return }
        do { rules = try RuleEditing.setAdapters(in: rules, targets: selectedTargets, adapters: selectedAdapters); selected = []; dirty = true; message = nil }
        catch { message = error.localizedDescription }
    }
    private func lookup() {
        let name = target, server = dns, generation = UUID()
        lookupGeneration = generation; lookingUp = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try DNSLookup.resolve(name, server: server) }
            DispatchQueue.main.async {
                guard lookupGeneration == generation else { return }
                lookingUp = false
                switch result {
                case .success(let value): message = value.addresses.joined(separator: ", ") + String(format: " (%.1f ms)", value.milliseconds)
                case .failure(let error): message = t("DNS lookup failed") + ": " + name + " — " + error.localizedDescription
                }
            }
        }
    }
    private func previewRoutes() {
        let snapshot = rules
        let interfaces = monitor.allAdapters.map { item in
            RouteInterface(name: item.bsdName, alias: item.serviceName ?? item.displayName,
                           mac: item.macAddress ?? "", gateway: item.gateway ?? "",
                           connected: item.isUp && !item.ipv4Addresses.isEmpty)
        }
        let noChanges = t("No route changes planned.")
        let lookupFailed = t("DNS lookup failed")
        let matches = t("Matches"), missing = t("Host route missing"), mismatch = t("Route mismatch"), unavailable = t("Route lookup unavailable")
        previewing = true
        DispatchQueue.global(qos: .userInitiated).async {
            var resolved: [String: [String]] = [:], lines: [String] = []
            for rule in snapshot {
                let key = DNSLookup.normalize(rule.target).lowercased()
                do { resolved[key] = try DNSLookup.resolve(key, server: rule.dns).addresses }
                catch { lines.append("\(lookupFailed): \(rule.target) — \(error.localizedDescription)") }
            }
            let plan = RoutePlanner.plan(rules: snapshot, interfaces: interfaces, resolved: resolved, previous: [:])
            for action in plan.actions {
                switch action {
                case .set(let ip, let route):
                    let status: String
                    switch RouteVerifier.verify(ip: ip, expected: route) {
                    case .matches: status = matches
                    case .missingHostRoute: status = missing
                    case .mismatch(let actual, let scoped): status = "\(mismatch): \(actual.gateway) (\(actual.interface))\(scoped ? " [scoped]" : "")"
                    case .unavailable(let error): status = "\(unavailable): \(error)"
                    }
                    lines.append("\(RouteDestination.display(ip)) → \(route.gateway) (\(route.interface)) — \(status)")
                case .delete(let ip, let route): lines.append("DELETE \(RouteDestination.display(ip)) → \(route.gateway) (\(route.interface))")
                }
            }
            lines.append(contentsOf: plan.warnings)
            if lines.isEmpty { lines.append(noChanges) }
            let text = lines.joined(separator: "\n")
            DispatchQueue.main.async { previewText = text; previewing = false; showPreview = true }
        }
    }
}
