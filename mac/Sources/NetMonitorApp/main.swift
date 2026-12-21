import AppKit
import Charts
import NetMonitorCore
import ServiceManagement
import SwiftUI
import UserNotifications

func localized(_ key: String) -> String {
    let language = UserDefaults.standard.string(forKey: "displayLanguage") ?? "system"
    let bundle = Bundle.module
    if language != "system", let path = bundle.path(forResource: language, ofType: "lproj"), let selected = Bundle(path: path) {
        return selected.localizedString(forKey: key, value: nil, table: nil)
    }
    return bundle.localizedString(forKey: key, value: nil, table: nil)
}

func readableMessage(_ message: String) -> String {
    guard message.localizedCaseInsensitiveContains("nodename nor servname provided, or not known") else { return message }
    return localized("The domain could not be resolved. Check the domain name, network connection, and DNS settings.") + "\n" + message
}

struct CopyableMessage: View {
    let message: String
    var isError = false
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(readableMessage(message)).textSelection(.enabled)
                .foregroundStyle(isError ? Color.red : Color.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(localized("Copy")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(readableMessage(message), forType: .string)
            }
        }
    }
}

@MainActor final class Monitor: ObservableObject {
    @Published var languageRevision = 0
    let demo = CommandLine.arguments.contains("--demo")
    let wifi = WiFiService(enabled: !CommandLine.arguments.contains("--demo"))
    @Published var adapters: [AdapterInfo] = []
    @Published var allAdapters: [AdapterInfo] = []
    @Published var samples: [String: ThroughputSample] = [:]
    @Published var counters: [String: InterfaceCounters] = [:]
    @Published var history: [String: [ThroughputSample]] = [:]
    @Published var error: String?
    @Published var settings = MonitorSettings()
    @Published var settingsError: String?
    @Published var status: TrafficStatus = .unconfigured
    @Published var connections: [TCPConnection] = []
    @Published var connectionError: String?
    @Published var helperStatus: String?
    @Published var checkingHelper = false
    @Published var mainState: MainInterfaceState?
    @Published var mainKnown = false
    @Published var mainBusy = false
    @Published var mainError: String?
    var statusChanged: ((TrafficStatus, TrafficStatus, Double, Double) -> Void)?
    let settingsStore = SettingsStore()
    private var tracker = ThroughputTracker()
    private var timer: Timer?
    private var connectionTimer: Timer?
    private var connectionRefreshInProgress = false
    private var wakeObserver: NSObjectProtocol?
    private var demoTick: UInt64 = 0

    func refreshMain() {
        HelperClient.mainStatus { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let value): self.mainState = value; self.mainKnown = true
                case .failure(let error): self.mainKnown = false; self.mainError = error.localizedDescription
                }
            }
        }
    }
    func changeMain(mac: String?) {
        guard !mainBusy else { return }
        mainBusy = true; mainError = nil
        let completion: (Result<String, Error>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.mainBusy = false
                if case .failure(let error) = result { self.mainError = error.localizedDescription }
                self.refreshMain()
            }
        }
        if let mac = mac { HelperClient.setMain(mac: mac, completion: completion) }
        else { HelperClient.clearMain(completion: completion) }
    }

    func checkHelper() {
        guard !checkingHelper else { return }
        checkingHelper = true
        HelperClient.status { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.checkingHelper = false
                switch result {
                case .success: self.helperStatus = nil; self.mainError = nil; self.refreshMain()
                case .failure(let error): self.helperStatus = localized("Cannot connect to the network service.") + " " + error.localizedDescription
                }
            }
        }
    }

    func start() {
        if demo {
            allAdapters = DemoData.adapters; adapters = DemoData.adapters; connections = DemoData.connections
            settings.configured = true
            settings.freeAdapters = [FreeAdapter(name: "Wi-Fi", mac: "02:00:00:00:00:01", kind: "wireless")]
            mainKnown = true
            mainState = MainInterfaceState(preference: MainInterfacePreference(mac: "02:00:00:00:00:01", serviceID: "demo", originalServiceOrder: ["demo"]), phase: .active)
            for _ in 0..<61 { tickDemo() }
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tickDemo() }
            }
            return
        }
        do { settings = try settingsStore.load() } catch { settingsError = error.localizedDescription }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard self != nil else { return }
            HelperClient.notifyWake { _ in }
        }
        refreshMain()
        tick()
        refreshConnections()
        connectionTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshConnections() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }
    private func tickDemo() {
        demoTick += 1
        counters = DemoData.counters(tick: demoTick)
        samples = tracker.update(counters, at: Double(demoTick))
        history = tracker.history
        status = .normal
        statusChanged?(.normal, .normal, samples.values.reduce(0) { $0 + $1.receivedPerSecond }, samples.values.reduce(0) { $0 + $1.sentPerSecond })
    }
    private func refreshConnections() {
        guard !connectionRefreshInProgress else { return }
        connectionRefreshInProgress = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Result { try TCPConnections.read() }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.connectionRefreshInProgress = false
                switch result {
                case .success(let connections): self.connections = connections; self.connectionError = nil
                case .failure(let error): self.connectionError = error.localizedDescription
                }
            }
        }
    }
    private func tick() {
        do {
            let counters = try InterfaceCounterReader.read()
            let now = ProcessInfo.processInfo.systemUptime
            allAdapters = AdapterDiscovery.list()
            wifi.refresh()
            adapters = allAdapters.filter { $0.isUp && !$0.ipv4Addresses.isEmpty }
                .sorted { ($0.isVirtual ? 1 : 0, $0.displayName) < ($1.isVirtual ? 1 : 0, $1.displayName) }
            let activeNames = Set(adapters.map(\.bsdName))
            self.counters = counters.filter { activeNames.contains($0.key) }
            samples = tracker.update(self.counters, at: now)
            history = tracker.history
            var rates: [String: [Double]] = [:]
            for adapter in adapters where !settings.isFree(adapter) {
                rates[adapter.bsdName] = (history[adapter.bsdName] ?? []).filter { now - $0.time <= 3.5 }.suffix(3).map { $0.receivedPerSecond + $0.sentPerSecond }
            }
            let old = status
            status = TrafficEvaluator.evaluate(configured: settings.configured, thresholdKBps: settings.paidThresholdKBps, routingIssue: false, rates: rates)
            let received = adapters.reduce(0.0) { $0 + (samples[$1.bsdName]?.receivedPerSecond ?? 0) }
            let sent = adapters.reduce(0.0) { $0 + (samples[$1.bsdName]?.sentPerSecond ?? 0) }
            statusChanged?(old, status, received, sent)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private func speed(_ value: Double) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(max(0, value)), countStyle: .file) + "/s"
}
private func bytes(_ value: UInt64?) -> String {
    guard let value = value else { return "-" }
    return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
}

private func adapterColor(_ name: String) -> Color {
    let colors: [Color] = [.blue, .orange, .purple, .green, .pink, .cyan, .indigo, .brown, .mint, .red]
    let hash = name.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
    return colors[Int(hash % UInt64(colors.count))]
}

@MainActor private func adapterLabel(_ adapter: AdapterInfo, wifi: WiFiService) -> String {
    guard adapter.kind == .wifi, let ssid = wifi.networks[adapter.bsdName] else { return adapter.displayName }
    return adapter.displayName + " (" + ssid + ")"
}

private func statusText(_ status: TrafficStatus, adapters: [AdapterInfo]) -> String {
    switch status {
    case .unconfigured: return localized("Free adapters not configured")
    case .normal: return localized("Normal")
    case .routingIssue: return localized("Routing issue")
    case let .paid(name, rate):
        let display = adapters.first { $0.bsdName == name }?.displayName ?? name
        return localized("Paid network in use") + ": " + display + " " + speed(rate)
    }
}

@MainActor private func mainStatusLabel(_ monitor: Monitor) -> String {
    let prefix = localized("Default free adapter") + ": "
    guard monitor.mainKnown else { return prefix + localized("Status unavailable") }
    guard let state = monitor.mainState else { return prefix + localized("System automatic") }
    guard let adapter = monitor.allAdapters.first(where: { $0.macAddress?.caseInsensitiveCompare(state.preference.mac) == .orderedSame }) else {
        return prefix + localized("Adapter not present")
    }
    let suffix = adapter.isUp && !adapter.ipv4Addresses.isEmpty ? "" : " (" + localized("Disconnected") + ")"
    return prefix + adapterLabel(adapter, wifi: monitor.wifi) + suffix
}

struct GraphView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject private var wifi: WiFiService
    @AppStorage("graph.hiddenAdapters") private var hiddenAdaptersJSON = "[]"
    private var hiddenAdapters: Set<String> {
        get { Set((try? JSONDecoder().decode([String].self, from: Data(hiddenAdaptersJSON.utf8))) ?? []) }
        nonmutating set { hiddenAdaptersJSON = String(decoding: (try? JSONEncoder().encode(newValue.sorted())) ?? Data("[]".utf8), as: UTF8.self) }
    }
    init(monitor: Monitor) { self.monitor = monitor; self.wifi = monitor.wifi }
    private var visibleAdapters: [AdapterInfo] {
        monitor.adapters.filter { !hiddenAdapters.contains($0.bsdName) }
    }
    var body: some View {
        VStack(alignment: .leading) {
            if let error = monitor.error { CopyableMessage(message: error, isError: true) }
            Menu {
                Button(localized("Show all adapters")) { hiddenAdapters.removeAll() }
                Button(localized("Hide all adapters")) { hiddenAdapters.formUnion(monitor.allAdapters.map(\.bsdName)) }
                Divider()
                ForEach(monitor.adapters) { adapter in
                    Toggle(adapterLabel(adapter, wifi: wifi), isOn: Binding(
                        get: { !hiddenAdapters.contains(adapter.bsdName) },
                        set: { visible in
                            if visible { hiddenAdapters.remove(adapter.bsdName) }
                            else { hiddenAdapters.insert(adapter.bsdName) }
                        }))
                }
            } label: {
                Label(localized("Filter adapters"), systemImage: "line.3.horizontal.decrease.circle")
            }
            chart
            Table(visibleAdapters) {
                TableColumn(localized("Adapter")) { adapter in
                    HStack { Circle().fill(adapterColor(adapter.bsdName)).frame(width: 8, height: 8); Text(adapterLabel(adapter, wifi: wifi)) }
                }
                TableColumn(localized("Address")) { Text($0.ipv4Addresses.joined(separator: ", ")) }
                TableColumn(localized("Download")) { Text(speed(monitor.samples[$0.bsdName]?.receivedPerSecond ?? 0)) }
                TableColumn(localized("Upload")) { Text(speed(monitor.samples[$0.bsdName]?.sentPerSecond ?? 0)) }
                TableColumn(localized("Total received")) { Text(bytes(monitor.counters[$0.bsdName]?.received)) }
                TableColumn(localized("Total sent")) { Text(bytes(monitor.counters[$0.bsdName]?.sent)) }
            }
            .frame(minHeight: 150)
        }.padding()
    }
    private var chart: some View {
        let histories = visibleAdapters.compactMap { monitor.history[$0.bsdName] }
        let latest = histories.compactMap { $0.last?.time }.max() ?? 60
        let maximum = histories.flatMap { $0 }.reduce(0.0) { max($0, $1.receivedPerSecond, $1.sentPerSecond) }
        return Chart {
                ForEach(visibleAdapters, id: \.bsdName) { adapter in
                    ForEach(Array((monitor.history[adapter.bsdName] ?? []).enumerated()), id: \.offset) { _, sample in
                        LineMark(x: .value("Time", sample.time), y: .value("Bytes/s", sample.receivedPerSecond), series: .value("Series", adapter.bsdName + "-rx"))
                            .foregroundStyle(adapterColor(adapter.bsdName))
                        LineMark(x: .value("Time", sample.time), y: .value("Bytes/s", sample.sentPerSecond), series: .value("Series", adapter.bsdName + "-tx"))
                            .foregroundStyle(adapterColor(adapter.bsdName))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [5, 3]))
                    }
                }
        }
        .chartXScale(domain: (latest - 60)...latest)
        .chartYScale(domain: 0...max(1, maximum * 1.1))
        .chartXAxis(.hidden)
        .frame(minHeight: 180)
    }
}

struct ContentView: View {
    @ObservedObject var monitor: Monitor
    @AppStorage("selectedTab") private var selection = -1
    var body: some View {
        VStack(spacing: 0) {
        TabView(selection: $selection) {
            ConnectionsView(monitor: monitor).tabItem { Text(localized("Connections")) }.tag(0)
            GraphView(monitor: monitor).tabItem { Text(localized("Graph")) }.tag(1)
            RulesView(monitor: monitor).tabItem { Text(localized("Rules")) }.tag(2)
            SettingsView(monitor: monitor).disabled(monitor.demo).tabItem { Text(localized("Settings")) }.tag(3)
        }
        HStack { Text("●").foregroundStyle(statusColor(monitor.status)); Text(statusText(monitor.status, adapters: monitor.allAdapters)); if monitor.demo { Text(localized("Demo mode")) }; Spacer() }.padding(8)
        }.frame(minWidth: 720, minHeight: 480)
         .onAppear { if !(0...3).contains(selection) { selection = monitor.settings.configured ? 1 : 3 } }
    }
}

private struct ConnectionRow: Identifiable {
    let connection: TCPConnection
    let adapter: String
    var id: String { connection.id }
    var process: String { connection.processName ?? "" }
    var pid: Int { Int(connection.pid ?? 0) }
    var local: String { connection.localAddress + ":" + connection.localPort }
    var remote: String { connection.remoteAddress + ":" + connection.remotePort }
    var state: String { connection.state }
}

struct ConnectionsView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject private var wifi: WiFiService
    init(monitor: Monitor) { self.monitor = monitor; self.wifi = monitor.wifi }
    @AppStorage("connections.hiddenAdapters") private var hiddenAdaptersJSON = "[]"
    @AppStorage("connections.showUnknownAdapter") private var showUnknownAdapter = true
    @AppStorage("connections.showLocalConnections") private var showLocalConnections = true
    @AppStorage("connections.showListening") private var showListening = true
    @AppStorage("connections.sortOrder") private var savedSortOrder = ""
    @State private var sortOrder = [KeyPathComparator(\ConnectionRow.process)]
    private var hiddenAdapters: Set<String> {
        get { Set((try? JSONDecoder().decode([String].self, from: Data(hiddenAdaptersJSON.utf8))) ?? []) }
        nonmutating set { hiddenAdaptersJSON = String(decoding: (try? JSONEncoder().encode(newValue.sorted())) ?? Data("[]".utf8), as: UTF8.self) }
    }
    private var sortOptions: [(String, KeyPathComparator<ConnectionRow>)] {
        [("process", KeyPathComparator(\ConnectionRow.process)), ("pid", KeyPathComparator(\ConnectionRow.pid)),
         ("local", KeyPathComparator(\ConnectionRow.local)), ("remote", KeyPathComparator(\ConnectionRow.remote)),
         ("state", KeyPathComparator(\ConnectionRow.state)), ("adapter", KeyPathComparator(\ConnectionRow.adapter))]
    }
    private func restoreSort() {
        let restored = savedSortOrder.split(separator: ",").compactMap { token -> KeyPathComparator<ConnectionRow>? in
            let parts = token.split(separator: ":")
            guard parts.count == 2, var comparator = sortOptions.first(where: { $0.0 == parts[0] })?.1 else { return nil }
            comparator.order = parts[1] == "reverse" ? .reverse : .forward
            return comparator
        }
        if !restored.isEmpty { sortOrder = restored }
    }
    private func persistSort() {
        savedSortOrder = sortOrder.compactMap { comparator in
            sortOptions.first { option in
                var candidate = option.1; candidate.order = comparator.order
                return candidate == comparator
            }.map { $0.0 + ":" + (comparator.order == .reverse ? "reverse" : "forward") }
        }.joined(separator: ",")
    }
    private func interface(_ connection: TCPConnection) -> AdapterInfo? {
        monitor.allAdapters.first { $0.ipv4Addresses.contains(connection.localAddress) }
    }
    private var filtered: [TCPConnection] {
        let addresses = Set(monitor.allAdapters.flatMap(\.ipv4Addresses))
        return monitor.connections.filter { connection in
            if connection.isListening {
                guard showListening else { return false }
            } else if !showLocalConnections && connection.isLocal(assignedAddresses: addresses) {
                return false
            }
            guard let adapter = interface(connection) else { return showUnknownAdapter }
            return !hiddenAdapters.contains(adapter.bsdName)
        }
    }
    private var sortedRows: [ConnectionRow] {
        filtered.map { connection in
            ConnectionRow(connection: connection, adapter: interface(connection).map { adapterLabel($0, wifi: wifi) } ?? "")
        }.sorted(using: sortOrder)
    }
    var body: some View {
        VStack(alignment: .leading) {
            HStack {
            Menu {
                Button(localized("Show all adapters")) { hiddenAdapters.removeAll(); showUnknownAdapter = true }
                Button(localized("Hide all adapters")) { hiddenAdapters.formUnion(monitor.allAdapters.map(\.bsdName)); showUnknownAdapter = false }
                Divider()
                ForEach(monitor.adapters) { adapter in
                    Toggle(adapterLabel(adapter, wifi: wifi), isOn: Binding(
                        get: { !hiddenAdapters.contains(adapter.bsdName) },
                        set: { visible in
                            if visible { hiddenAdapters.remove(adapter.bsdName) }
                            else { hiddenAdapters.insert(adapter.bsdName) }
                        }))
                }
                Toggle(localized("Unknown adapter"), isOn: $showUnknownAdapter)
            } label: {
                Label(localized("Filter adapters"), systemImage: "line.3.horizontal.decrease.circle")
            }
            Toggle(localized("Include local connections"), isOn: $showLocalConnections)
            Toggle(localized("Include listening"), isOn: $showListening)
            Spacer()
            }
            if let error = monitor.connectionError { CopyableMessage(message: error, isError: true) }
            Table(sortedRows, sortOrder: $sortOrder) {
                TableColumn(localized("Process"), value: \.process) { Text($0.process.isEmpty ? "-" : $0.process) }
                TableColumn("PID", value: \.pid) { Text($0.connection.pid.map(String.init) ?? "-") }
                TableColumn(localized("Local"), value: \.local)
                TableColumn(localized("Remote"), value: \.remote)
                TableColumn(localized("State"), value: \.state)
                TableColumn(localized("Adapter"), value: \.adapter) { Text($0.adapter.isEmpty ? "-" : $0.adapter) }
                TableColumn(localized("Rule")) { _ in Text("-") }
            }
        }.padding().onAppear(perform: restoreSort)
        .onChange(of: sortOrder) { _, _ in persistSort() }
    }
}

private func statusColor(_ status: TrafficStatus) -> Color {
    switch status { case .unconfigured: return .gray; case .normal: return .green; case .routingIssue: return .yellow; case .paid: return .red }
}

struct SettingsView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject private var wifi: WiFiService
    init(monitor: Monitor) { self.monitor = monitor; self.wifi = monitor.wifi }
    @State private var draft = MonitorSettings()
    @State private var saveError: String?
    @State private var mainMAC = ""
    @State private var initializedMain = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(localized("Free adapters")).font(.headline)
            List {
                ForEach(monitor.allAdapters.filter { !$0.isVirtual && $0.macAddress != nil }) { adapter in
                    Toggle(isOn: Binding(get: { draft.isFree(adapter) }, set: { selected in
                        draft.freeAdapters.removeAll { $0.matches(adapter) }
                        if selected {
                            draft.freeAdapters.append(FreeAdapter(name: adapter.serviceName ?? adapter.displayName,
                                mac: adapter.macAddress ?? "", description: adapter.displayName,
                                kind: adapter.kind == .wifi ? "wireless" : "wired"))
                        }
                    })) {
                        Text(adapterLabel(adapter, wifi: wifi) + (adapter.isUp && !adapter.ipv4Addresses.isEmpty ? "" : " (" + localized("Disconnected") + ")"))
                    }.foregroundStyle(adapter.isUp && !adapter.ipv4Addresses.isEmpty ? .primary : .secondary)
                }
                ForEach(draft.freeAdapters.filter { entry in !monitor.allAdapters.contains { entry.matches($0) } }) { entry in
                    Toggle(entry.name + " (" + localized("Not present, saved") + ")", isOn: Binding(get: { true }, set: { selected in
                        if !selected { draft.freeAdapters.removeAll { $0.id == entry.id } }
                    })).foregroundStyle(.secondary)
                }
            }
            HStack {
                Text(localized("Wi-Fi names require location access"))
                if wifi.authorization == .notDetermined {
                    Button(localized("Allow location access")) { wifi.requestAccess() }
                } else if wifi.authorization == .denied || wifi.authorization == .restricted {
                    Text(localized("Location access denied")).foregroundStyle(.secondary)
                }
            }
            if !monitor.mainKnown {
                HStack {
                    Button(localized("Retry connection")) { monitor.checkHelper() }.disabled(monitor.checkingHelper)
                    if let status = monitor.helperStatus { CopyableMessage(message: status) }
                }
            }
            mainSection
            HStack {
                Text(localized("Paid threshold (KB/s)"))
                TextField("", value: $draft.paidThresholdKBps, format: .number).frame(width: 100)
                Spacer()
                Button(localized("Revert")) { draft = monitor.settings; mainMAC = monitor.mainState?.preference.mac ?? ""; saveError = nil }
                Button(localized("Save"), action: saveSettings)
                    .disabled(monitor.settingsError != nil || monitor.mainBusy || !monitor.mainKnown || mainMAC.isEmpty || !eligibleDefaults.contains { $0.macAddress?.caseInsensitiveCompare(mainMAC) == .orderedSame })
            }
            if let error = saveError ?? monitor.settingsError { CopyableMessage(message: error, isError: true) }
        }.padding().onAppear { draft = monitor.settings; initializeMain() }
        .onChange(of: monitor.mainKnown) { _, _ in initializeMain() }
    }
    private var eligibleDefaults: [AdapterInfo] {
        monitor.allAdapters.filter { !$0.isVirtual && $0.macAddress != nil && ($0.kind == .wifi || $0.kind == .ethernet) && draft.isFree($0) }
    }
    private func initializeMain() {
        guard monitor.mainKnown && !initializedMain else { return }
        mainMAC = monitor.mainState?.preference.mac ?? ""
        initializedMain = true
    }
    private var mainSection: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker(localized("Default free adapter"), selection: $mainMAC) {
                    Text(localized("Select adapter")).tag("")
                    ForEach(eligibleDefaults) { item in
                        Text(adapterLabel(item, wifi: wifi)).tag(item.macAddress ?? "")
                    }
                }.frame(width: 300)
                Button(localized("Restore service order")) { monitor.changeMain(mac: nil) }
                    .disabled(monitor.mainBusy || !monitor.mainKnown || monitor.mainState == nil)
            }
            Text(localized("Select a free adapter as the default, then add rules for exceptions."))
                .foregroundStyle(.secondary)
            if monitor.mainKnown, let state = monitor.mainState { Text(mainLabel(state)) }
            if let error = monitor.mainError { CopyableMessage(message: error, isError: true) }
        }
    }
    private func mainLabel(_ state: MainInterfaceState) -> String {
        let mac = state.preference.mac
        let device = monitor.allAdapters.first { $0.macAddress?.caseInsensitiveCompare(mac) == .orderedSame }
        let title = device.map { adapterLabel($0, wifi: wifi) } ?? mac
        return localized("Default free adapter") + ": " + title + " (" + localized(state.phase.rawValue) + ")"
    }
    private func saveSettings() {
        guard !monitor.mainBusy else { return }
        var updated = draft
        updated.configured = true
        monitor.mainBusy = true
        monitor.mainError = nil
        saveError = nil
        HelperClient.setMain(mac: mainMAC) { result in
            DispatchQueue.main.async {
                monitor.mainBusy = false
                switch result {
                case .success:
                    do {
                        try monitor.settingsStore.save(updated)
                        monitor.settings = updated; draft = updated; monitor.settingsError = nil
                    } catch {
                        saveError = localized("Default adapter may have changed, but settings could not be saved.") + " " + error.localizedDescription
                    }
                case .failure(let error):
                    saveError = localized("Could not apply the default adapter; network settings may have changed.") + " " + error.localizedDescription
                }
                monitor.refreshMain()
            }
        }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var window: NSWindow?
    private var loginItem: NSMenuItem?
    private var mainItem: NSMenuItem?
    private let monitor = Monitor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        rebuildMenu()
        monitor.statusChanged = { [weak self] previous, current, rx, tx in
            self?.updateStatus(previous: previous, current: current, received: rx, sent: tx)
        }
        monitor.start()
        if !CommandLine.arguments.contains("--tray") { openWindow() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openWindow()   // re-launching (Finder, Spotlight, `open`) brings the window back
        return true
    }
    private func rebuildMenu() {
        let menu = NSMenu()
        menu.delegate = self
        let open = menu.addItem(withTitle: localized("Open NetMonitor"), action: #selector(openWindow), keyEquivalent: "o")
        open.target = self
        let main = menu.addItem(withTitle: localized("Default free adapter"), action: nil, keyEquivalent: "")
        main.isEnabled = false
        mainItem = main
        if !monitor.demo {
            let login = menu.addItem(withTitle: localized("Open at login"), action: #selector(toggleLogin), keyEquivalent: "")
            login.target = self
            loginItem = login
            refreshLoginItem()
        }
        let languageItem = menu.addItem(withTitle: localized("Language"), action: nil, keyEquivalent: "")
        let languageMenu = NSMenu()
        let selected = UserDefaults.standard.string(forKey: "displayLanguage") ?? "system"
        for (name, code) in [(localized("System language"), "system"), ("한국어", "ko"), ("English", "en")] {
            let option = languageMenu.addItem(withTitle: name, action: #selector(changeLanguage(_:)), keyEquivalent: "")
            option.target = self; option.representedObject = code
            option.state = selected == code ? .on : .off
        }
        languageItem.submenu = languageMenu
        menu.addItem(.separator())
        menu.addItem(withTitle: localized("Quit NetMonitor"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem?.menu = menu
    }
    @objc private func changeLanguage(_ sender: NSMenuItem) {
        guard let language = sender.representedObject as? String else { return }
        UserDefaults.standard.set(language, forKey: "displayLanguage")
        monitor.languageRevision += 1
        installEditMenu()
        rebuildMenu()
        mainItem?.title = mainStatusLabel(monitor)
    }
    private func installEditMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        appItem.submenu = NSMenu()
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let edit = NSMenu(title: localized("Edit"))
        editItem.submenu = edit
        edit.addItem(withTitle: localized("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: localized("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: localized("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: localized("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: localized("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: localized("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = mainMenu
    }
    func menuWillOpen(_ menu: NSMenu) {
        mainItem?.title = mainStatusLabel(monitor)
        if !monitor.demo { refreshLoginItem(); monitor.refreshMain() }
    }
    private func refreshLoginItem() {
        let state = SMAppService.mainApp.status
        loginItem?.state = state == .enabled ? .on : .off
        loginItem?.title = state == .requiresApproval ? localized("Login item requires approval") : localized("Open at login")
    }
    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
            refreshLoginItem()
        } catch {
            let alert = NSAlert()
            alert.messageText = localized("Could not change login item")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
            refreshLoginItem()
        }
    }
    private func updateStatus(previous: TrafficStatus, current: TrafficStatus, received: Double, sent: Double) {
        let color: NSColor
        switch current { case .unconfigured: color = .systemGray; case .normal: color = .systemGreen; case .routingIssue: color = .systemYellow; case .paid: color = .systemRed }
        let icon = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            color.setFill(); NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 12, height: 12)).fill(); return true
        }
        icon.isTemplate = false
        statusItem?.button?.image = icon
        mainItem?.title = mainStatusLabel(monitor)
        let message = statusText(current, adapters: monitor.allAdapters)
        statusItem?.button?.toolTip = message + "  ↓ " + speed(received) + "  ↑ " + speed(sent)
        // Notify once on entry into paid use, not on rate changes while already paid.
        if case .paid = current {
            if case .paid = previous { return }
            let center = UNUserNotificationCenter.current()
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                guard granted else { return }
                let content = UNMutableNotificationContent()
                content.title = "NetMonitor"; content.body = message; content.sound = .default
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            }
        }
    }
    @objc private func openWindow() {
        if window == nil {
            let newWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 840, height: 540), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            newWindow.title = NetMonitorCore.name
            newWindow.center()
            newWindow.isReleasedWhenClosed = false
            newWindow.delegate = self
            newWindow.contentView = NSHostingView(rootView: ContentView(monitor: monitor))
            window = newWindow
        }
        // Show in the Dock and Cmd+Tab while the window is open.
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.hide(nil)   // X hides the app (like Cmd+H); Dock icon / Cmd+Tab brings it back
        return false
    }
}

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
