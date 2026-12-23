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
    /// Index of the rule being edited in the form below (nil while adding a new rule).
    @State private var editingIndex: Int?
    /// Hosts the looked-up page loads its parts from (style sheets, scripts, images) that have no rule yet.
    @State private var relatedHosts: [String] = []
    @State private var lookupGeneration = UUID()
    @State private var previewing = false
    /// Route preview result per rule (normalized lowercased target): short text for the column, per-address detail for the tooltip.
    @State private var ruleStatus: [String: RuleRouteStatus] = [:]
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
                Button(t(previewing ? "Checking routes…" : "Preview routes"), action: previewRoutes).disabled(previewing || rules.isEmpty)
                Button(t("Save and apply rules"), action: saveHelperRules).disabled(serverRevision == nil)
                if serverRevision == nil { Button(t("Retry connection"), action: refreshStoredRules) }
                Spacer()
            }
            Text(t("Saving applies routes immediately.")).foregroundStyle(.secondary)
            HStack {
                let allSelected = !rules.isEmpty && selected.count == rules.count
                Button(t(allSelected ? "Deselect all" : "Select all")) {
                    selected = allSelected ? [] : Set(rules.indices)
                }.disabled(rules.isEmpty)
                Button(t("Edit"), action: beginEdit).disabled(selected.count != 1)
                    .help(t("Select one rule to edit its destination, adapter and DNS below."))
                Button(t("Delete selected"), action: deleteSelected).disabled(selected.isEmpty)
                Button(t("Change selected"), action: changeSelected).disabled(selected.isEmpty || !hasValidPriority)
                Spacer()
            }
            HStack {
                Text("").frame(width: 20)
                Text(t("Destination")).frame(width: 200, alignment: .leading)
                Text(t("Adapter")).frame(width: 170, alignment: .leading)
                Text(t("DNS")).frame(width: 110, alignment: .leading)
                Text(t("Route status")).frame(minWidth: 160, alignment: .leading)
                Spacer()
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
            List {
                ForEach(rules.indices, id: \.self) { index in
                    HStack {
                        Toggle("", isOn: Binding(get: { selected.contains(index) }, set: { value in
                            if value { selected.insert(index) } else { selected.remove(index) }
                        })).labelsHidden().frame(width: 20)
                        Text(rules[index].target).lineLimit(1).truncationMode(.middle).frame(width: 200, alignment: .leading)
                        Text(rules[index].aliases.joined(separator: " → ")).lineLimit(1).frame(width: 170, alignment: .leading)
                        Text(rules[index].dns ?? t("System DNS")).foregroundStyle(.secondary).lineLimit(1).frame(width: 110, alignment: .leading)
                        statusCell(for: rules[index]).frame(minWidth: 160, alignment: .leading)
                        Spacer()
                    }
                }
            }
            HStack {
                TextField(t("Domain or IPv4"), text: $target)
                TextField(t("DNS (optional)"), text: $dns).frame(width: 160)
                Button(t(lookingUp ? "Looking up…" : "Lookup"), action: lookup).disabled(lookingUp || target.isEmpty)
            }
            if !relatedHosts.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(t("Related addresses:")).foregroundStyle(.secondary)
                    Text(relatedHosts.joined(separator: ", ")).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    Button(t("Add related"), action: addRelated).disabled(!hasValidPriority)
                        .help(t("Adds these addresses with the adapter selected below."))
                }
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
                if editingIndex != nil {
                    Button(t("Cancel edit"), action: endEdit)
                    Button(t("Save changes"), action: saveEdit).disabled(!hasValidPriority || target.isEmpty)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(t("Add"), action: addRule).disabled(!hasValidPriority || target.isEmpty)
                }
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
            if let message = message { CopyableMessage(message: message) }
        }.padding().disabled(serverBusy || monitor.demo || !draftReady)
        .onAppear { initializeRules() }
        .onChange(of: rules) { _, updated in
            if let index = editingIndex, !updated.indices.contains(index) { editingIndex = nil }
            let keys = Set(updated.map { DNSLookup.normalize($0.target).lowercased() })
            ruleStatus = ruleStatus.filter { keys.contains($0.key) }
            guard draftReady && !monitor.demo else { return }
            do {
                try FileManager.default.createDirectory(at: draftURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(updated).write(to: draftURL, options: .atomic)
                draftAvailable = true
            } catch { message = t("Could not save the rule draft.") + " " + error.localizedDescription }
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
                    if let c = report.counts {
                        message = t("Synchronization completed.") + " " + [
                            "\(t("Added")) \(c.added)", "\(t("Changed")) \(c.changed)",
                            "\(t("Removed")) \(c.removed)", "\(t("Restored")) \(c.restored)"
                        ].joined(separator: " · ")
                        if !report.warnings.isEmpty { message! += "\n" + t("Skipped:") + " " + report.warnings.joined(separator: "; ") }
                    } else {
                        message = t("Synchronization completed. Planned changes:") + " \(report.plannedChanges)"
                    }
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
    private func beginEdit() {
        guard selected.count == 1, let index = selected.first, rules.indices.contains(index) else { return }
        let rule = rules[index]
        // map the rule's adapters (by MAC first, then by name) back to the adapters this Mac has now
        let names: [String] = rule.aliases.enumerated().compactMap { position, alias in
            let mac = rule.macs.indices.contains(position) ? rule.macs[position] : ""
            let found = monitor.allAdapters.first { !mac.isEmpty && $0.macAddress?.caseInsensitiveCompare(mac) == .orderedSame }
                ?? monitor.allAdapters.first { ($0.serviceName ?? $0.displayName) == alias }
            return found?.bsdName
        }
        editingIndex = index
        target = rule.target; dns = rule.dns ?? ""; firstOnly = !rule.allRecords; relatedHosts = []
        adapter = names.first ?? ""
        useFallback = names.count > 1; priority = names.count > 1 ? names : []
        message = names.count == rule.aliases.count ? t("Editing rule. Change the values below and save.")
            : t("Editing rule. Some adapters of this rule are not on this Mac; choose them again.")
    }
    private func endEdit() {
        editingIndex = nil; target = ""; dns = ""; firstOnly = false; useFallback = false; priority = []; message = nil
    }
    private func saveEdit() {
        guard let index = editingIndex, hasValidPriority else { return }
        do {
            rules = try RuleEditing.replace(in: rules, at: index, target: target, adapters: selectedAdapters, dns: dns, allRecords: !firstOnly)
            selected = []; dirty = true
            endEdit()
            message = t("Rule changed. Save and apply rules to update routes.")
        } catch { message = error.localizedDescription }
    }
    private func addRelated() {
        guard hasValidPriority else { return }
        var updated = rules, added: [String] = [], failed: [String] = []
        for host in relatedHosts {
            do { updated = try RuleEditing.add(to: updated, target: host, adapters: selectedAdapters, dns: dns, allRecords: !firstOnly); added.append(host) }
            catch { failed.append("\(host) (\(error.localizedDescription))") }
        }
        rules = updated; relatedHosts = []; selected = []; dirty = true
        message = t("Added related addresses:") + " " + added.joined(separator: ", ")
            + (failed.isEmpty ? "" : "\n" + t("Not added:") + " " + failed.joined(separator: ", "))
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
        let name = DNSLookup.normalize(target).lowercased(), server = dns, generation = UUID()
        let existing = Set(rules.map { DNSLookup.normalize($0.target).lowercased() })
        lookupGeneration = generation; lookingUp = true; relatedHosts = []
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try DNSLookup.resolve(name, server: server) }
            var literal = in_addr()
            let isName = inet_pton(AF_INET, name, &literal) != 1 && !CloudFrontRanges.isTarget(name)
            // Only a name that resolves can be a web page worth scanning for the hosts it loads parts from.
            var related: [String] = [], relatedError: String?
            if isName, case .success = result {
                do {
                    for host in try RelatedHosts.discover(name) where !existing.contains(host) {
                        if let found = try? DNSLookup.resolve(host, server: server), !found.addresses.isEmpty { related.append(host) }
                    }
                } catch { relatedError = error.localizedDescription }
            }
            DispatchQueue.main.async {
                guard lookupGeneration == generation else { return }
                lookingUp = false
                relatedHosts = related
                switch result {
                case .success(let value):
                    message = value.addresses.joined(separator: ", ") + String(format: " (%.1f ms)", value.milliseconds)
                    if let relatedError { message! += "\n" + t("Could not read the page for related addresses:") + " " + relatedError }
                    else if isName && related.isEmpty { message! += "\n" + t("No related addresses without a rule.") }
                case .failure(let error): message = t("DNS lookup failed") + ": " + name + " — " + error.localizedDescription
                }
            }
        }
    }
    @ViewBuilder private func statusCell(for rule: RouteRule) -> some View {
        let key = DNSLookup.normalize(rule.target).lowercased()
        if previewing && ruleStatus[key] == nil {
            Text(t("Checking…")).foregroundStyle(.secondary)
        } else if let status = ruleStatus[key] {
            Text(status.summary).lineLimit(1)
                .foregroundStyle(status.ok ? Color.green : Color.orange)
                .help(status.detail)
        } else {
            Text("—").foregroundStyle(.secondary).help(t("Press Preview routes to check."))
        }
    }
    private func previewRoutes() {
        let snapshot = rules
        let interfaces = monitor.allAdapters.map { item in
            RouteInterface(name: item.bsdName, alias: item.serviceName ?? item.displayName,
                           mac: item.macAddress ?? "", gateway: item.gateway ?? "",
                           connected: item.isUp && !item.ipv4Addresses.isEmpty)
        }
        let lookupFailed = t("DNS lookup failed"), noRoutes = t("No routes planned")
        let matches = t("Matches"), missing = t("Host route missing"), mismatch = t("Route mismatch"), unavailable = t("Route lookup unavailable")
        previewing = true; ruleStatus = [:]; message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            var resolved: [String: [String]] = [:], failed: [String: String] = [:]
            for rule in snapshot {
                let key = DNSLookup.normalize(rule.target).lowercased()
                do { resolved[key] = try DNSLookup.resolve(key, server: rule.dns).addresses }
                catch { failed[key] = error.localizedDescription }
            }
            let plan = RoutePlanner.plan(rules: snapshot, interfaces: interfaces, resolved: resolved, previous: [:])
            var result: [String: RuleRouteStatus] = [:]
            for rule in snapshot {
                let key = DNSLookup.normalize(rule.target).lowercased()
                if let error = failed[key] {
                    result[key] = RuleRouteStatus(summary: lookupFailed, detail: error, ok: false); continue
                }
                let routes = plan.desiredByTarget[key] ?? [:]
                guard !routes.isEmpty else {
                    let reason = plan.warnings.first { $0.hasSuffix(": \(rule.target)") } ?? noRoutes
                    result[key] = RuleRouteStatus(summary: noRoutes, detail: reason, ok: false); continue
                }
                var ok = 0, absent = 0, wrong = 0, lines: [String] = []
                for (ip, route) in routes.sorted(by: { $0.key < $1.key }) {
                    let status: String
                    switch RouteVerifier.verify(ip: ip, expected: route) {
                    case .matches: ok += 1; status = matches
                    case .missingHostRoute: absent += 1; status = missing
                    case .mismatch(let actual, let scoped): wrong += 1; status = "\(mismatch): \(actual.gateway) (\(actual.interface))\(scoped ? " [scoped]" : "")"
                    case .unavailable(let error): wrong += 1; status = "\(unavailable): \(error)"
                    }
                    lines.append("\(RouteDestination.display(ip)) → \(route.gateway) (\(route.interface)) — \(status)")
                }
                var parts = ["\(matches) \(ok)/\(routes.count)"]
                if absent > 0 { parts.append("\(missing) \(absent)") }
                if wrong > 0 { parts.append("\(mismatch) \(wrong)") }
                result[key] = RuleRouteStatus(summary: parts.joined(separator: " · "), detail: lines.joined(separator: "\n"), ok: ok == routes.count)
            }
            let warnings = plan.warnings
            DispatchQueue.main.async {
                ruleStatus = result; previewing = false
                if !warnings.isEmpty { message = warnings.joined(separator: "\n") }
            }
        }
    }
}

struct RuleRouteStatus: Equatable {
    let summary: String
    let detail: String
    let ok: Bool
}
