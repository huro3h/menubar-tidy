import AppKit
import SwiftUI

let home = FileManager.default.homeDirectoryForCurrentUser
let positionPrefix = "NSStatusItem Preferred Position "
let iconAutosave = "menubar-tidy-icon"
let separatorAutosave = "menubar-tidy-separator"
let collapsedLength: CGFloat = 10_000
let defaultLayoutURL = home.appendingPathComponent("Library/Application Support/menubar-tidy/menubar-tidy-layout.json")
let layoutPathKey = "LayoutPath"
let spacingKeys = ["NSStatusItemSpacing", "NSStatusItemSelectionPadding"]
let spacingChoices = [2, 4, 6, 8, 10, 12, 16]
let restartExitCode: Int32 = 75
let ownExecutablePath = Bundle.main.executablePath ?? CommandLine.arguments[0]

func log(_ message: String) {
  print("\(ISO8601DateFormatter().string(from: Date())) \(message)")
  fflush(stdout)
}

func onMain<T>(_ body: () -> T) -> T {
  Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)
}

struct AppEntry: Codable {
  var name: String
  var bundleID: String?
  var executablePath: String?
  var appPath: String?
  var domain: String
  var positions: [String: Double]

  var isSelf: Bool { bundleID == nil && executablePath == ownExecutablePath }

  func runningInstances() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { app in
      if let id = bundleID { return app.bundleIdentifier == id }
      return app.executableURL?.path == executablePath
    }
  }
}

struct SavedLayout: Codable {
  var savedAt: Date
  var apps: [AppEntry]
  var menuBar: [String: Double]?
}

enum Prefs {
  static func positions(in domain: String) -> [String: Double] {
    let d = domain as CFString
    CFPreferencesAppSynchronize(d)
    guard let keys = CFPreferencesCopyKeyList(d, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] else {
      return [:]
    }
    var result: [String: Double] = [:]
    for key in keys where key.hasPrefix(positionPrefix) {
      if let n = CFPreferencesCopyValue(key as CFString, d, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber {
        result[key] = n.doubleValue
      }
    }
    return result
  }

  static func write(_ positions: [String: Double], to domain: String) {
    let d = domain as CFString
    for (key, value) in positions {
      CFPreferencesSetValue(key as CFString, NSNumber(value: value), d, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
    CFPreferencesAppSynchronize(d)
  }

  static func spacing() -> Int? {
    let v = CFPreferencesCopyValue(spacingKeys[0] as CFString, kCFPreferencesAnyApplication,
                                   kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? NSNumber
    return v?.intValue
  }

  static func setSpacing(_ value: Int?) {
    for key in spacingKeys {
      CFPreferencesSetValue(key as CFString, value.map { NSNumber(value: $0) }, kCFPreferencesAnyApplication,
                            kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
    CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
  }
}

enum ContainerPrefs {
  typealias CopyFn = @convention(c) (CFString, CFString, CFString, CFString, CFString) -> Unmanaged<CFPropertyList>?
  typealias SetFn = @convention(c) (CFString, CFPropertyList?, CFString, CFString, CFString, CFString) -> Void
  typealias SyncFn = @convention(c) (CFString, CFString, CFString, CFString) -> DarwinBoolean

  static let functions: (CopyFn, SetFn, SyncFn)? = {
    guard let h = dlopen("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_NOW),
          let c = dlsym(h, "_CFPreferencesCopyValueWithContainer"),
          let s = dlsym(h, "_CFPreferencesSetValueWithContainer"),
          let y = dlsym(h, "_CFPreferencesSynchronizeWithContainer") else { return nil }
    return (unsafeBitCast(c, to: CopyFn.self), unsafeBitCast(s, to: SetFn.self), unsafeBitCast(y, to: SyncFn.self))
  }()

  static func copy(_ key: String, appID: String, container: String) -> Any? {
    guard let (copy, _, sync) = functions else { return nil }
    _ = sync(appID as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container as CFString)
    return copy(key as CFString, appID as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost,
                container as CFString)?.takeRetainedValue()
  }

  static func set(_ key: String, _ value: CFPropertyList, appID: String, container: String) -> Bool {
    guard let (_, setValue, sync) = functions else { return false }
    setValue(key as CFString, value, appID as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container as CFString)
    return sync(appID as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost, container as CFString).boolValue
  }
}

enum TrackedApps {
  static let key = "trackedApplications"
  static let appID = "group.com.apple.controlcenter"
  static let container = home.appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter").path

  static func read() -> [Any]? {
    guard let data = ContainerPrefs.copy(key, appID: appID, container: container) as? Data,
          let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [Any],
          list.count % 2 == 0 else { return nil }
    return list
  }

  static func id(ofKey key: Any) -> String? {
    guard let key = key as? [String: Any] else { return nil }
    if let id = (key["bundle"] as? [String: Any])?["_0"] as? String { return id }
    if let url = ((key["adhocBinary"] as? [String: Any])?["_0"] as? [String: Any])?["relative"] as? String {
      return URL(string: url)?.path
    }
    return nil
  }

  static func displayName(of id: String) -> String {
    if id.hasPrefix("/") { return (id as NSString).lastPathComponent }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
      return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
    return id
  }

  static func icon(of id: String) -> NSImage {
    if id.hasPrefix("/") { return NSWorkspace.shared.icon(forFile: id) }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
      return NSWorkspace.shared.icon(forFile: url.path)
    }
    return NSWorkspace.shared.icon(for: .application)
  }

  static func states() -> [String: Bool]? {
    guard let list = read() else { return nil }
    var result: [String: Bool] = [:]
    for i in stride(from: 0, to: list.count, by: 2) {
      guard let id = id(ofKey: list[i]), let value = list[i + 1] as? [String: Any],
            let allowed = value["isAllowed"] as? Bool else { continue }
      result[id] = allowed
    }
    return result
  }

  @discardableResult
  static func set(_ changes: [String: Bool]) -> Set<String> {
    guard !changes.isEmpty, var list = read() else { return [] }
    var applied = Set<String>()
    for i in stride(from: 0, to: list.count, by: 2) {
      guard let id = id(ofKey: list[i]), let allowed = changes[id],
            var value = list[i + 1] as? [String: Any], value["isAllowed"] is Bool else { continue }
      value["isAllowed"] = allowed
      list[i + 1] = value
      applied.insert(id)
    }
    guard !applied.isEmpty,
          let data = try? PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0) else { return [] }
    guard ContainerPrefs.set(key, data as CFData, appID: appID, container: container) else { return [] }
    return applied
  }
}

enum MenuBarPositions {
  static let key = "TrailingItemPreferredPositions"
  static let appID = "com.apple.MenuBar"
  static let container = home.appendingPathComponent("Library/Group Containers/com.apple.MenuBar").path

  static func read() -> [String: Double]? {
    guard let dict = ContainerPrefs.copy(key, appID: appID, container: container) as? [String: Any] else { return nil }
    return dict.compactMapValues { ($0 as? NSNumber)?.doubleValue }
  }

  static func drifted(from saved: [String: Double], current: [String: Double]) -> [String] {
    saved.compactMap { key, value in
      guard let now = current[key], abs(now - value) > 0.5 else { return nil }
      return key
    }
  }

  static func restore(_ saved: [String: Double]) -> Int? {
    guard var current = read() else { return nil }
    let keys = drifted(from: saved, current: current)
    guard !keys.isEmpty else { return 0 }
    for key in keys { current[key] = saved[key] }
    return ContainerPrefs.set(key, current as NSDictionary, appID: appID, container: container) ? keys.count : nil
  }

  static func displayName(of item: String) -> String {
    if item.hasPrefix("module:") { return String(item.dropFirst("module:".count)) }
    guard item.hasPrefix("status:") else { return item }
    let owner = item.dropFirst("status:".count).components(separatedBy: "::")[0]
    return TrackedApps.displayName(of: owner)
  }
}

let usesAllowList: Bool = {
  if #available(macOS 27, *) { return true }
  return false
}()

enum Concealer {
  static let hiddenKey = "HiddenApps"
  static let concealedKey = "ConcealedApps"

  static var hidden: [String] {
    get { UserDefaults.standard.stringArray(forKey: hiddenKey) ?? [] }
    set { UserDefaults.standard.set(newValue.sorted(), forKey: hiddenKey); UserDefaults.standard.synchronize() }
  }

  static var concealed: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: concealedKey) ?? []) }
    set { UserDefaults.standard.set(newValue.sorted(), forKey: concealedKey); UserDefaults.standard.synchronize() }
  }

  @discardableResult
  static func apply(hide: Bool) -> Bool {
    guard let states = TrackedApps.states() else { return false }
    let desired = hide ? Set(hidden).subtracting([ownExecutablePath]) : []
    var record = concealed
    var changes: [String: Bool] = [:]
    for id in record where !desired.contains(id) {
      if states[id] == nil { record.remove(id) } else { changes[id] = true }
    }
    for id in desired where states[id] == true { changes[id] = false }
    guard !changes.isEmpty else {
      if record != concealed { concealed = record }
      return true
    }
    let concealing = Set(changes.filter { !$0.value }.keys)
    concealed = record.union(concealing)
    let applied = TrackedApps.set(changes)
    record.formUnion(concealing.intersection(applied))
    record.subtract(changes.filter { $0.value }.keys.filter(applied.contains))
    concealed = record
    for (id, allowed) in changes where applied.contains(id) {
      log("\(TrackedApps.displayName(of: id)): \(allowed ? "表示に戻しました" : "隠しました")")
    }
    return applied.count == changes.count
  }
}

func prefsDomain(for app: NSRunningApplication) -> String? {
  if let id = app.bundleIdentifier {
    let container = home.appendingPathComponent("Library/Containers/\(id)/Data/Library/Preferences/\(id).plist").path
    return FileManager.default.fileExists(atPath: container) ? container : id
  }
  return app.executableURL?.lastPathComponent
}

func menuBarApps() -> [AppEntry] {
  guard let windows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [] }
  let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
  var pids = Set<pid_t>()
  for w in windows where (w[kCGWindowLayer as String] as? Int) == statusLevel {
    if let pid = w[kCGWindowOwnerPID as String] as? pid_t { pids.insert(pid) }
  }
  var entries: [AppEntry] = []
  for pid in pids {
    guard let app = NSRunningApplication(processIdentifier: pid), let domain = prefsDomain(for: app) else { continue }
    entries.append(AppEntry(
      name: app.localizedName ?? app.executableURL?.lastPathComponent ?? "pid \(pid)",
      bundleID: app.bundleIdentifier,
      executablePath: app.executableURL?.path,
      appPath: app.bundleIdentifier == nil ? nil : app.bundleURL?.path,
      domain: domain,
      positions: Prefs.positions(in: domain)))
  }
  return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

func layoutURL() -> URL {
  CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
  guard let path = UserDefaults.standard.string(forKey: layoutPathKey), !path.isEmpty else { return defaultLayoutURL }
  return URL(fileURLWithPath: expandHome(path))
}

func resolvingFinalSymlinks(_ url: URL) -> URL {
  var current = url
  for _ in 0..<16 {
    guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else { break }
    current = URL(fileURLWithPath: expandHome(dest), relativeTo: current.deletingLastPathComponent()).standardizedFileURL
  }
  return current
}

func abbreviateHome(_ path: String) -> String {
  path.hasPrefix(home.path + "/") ? "~" + path.dropFirst(home.path.count) : path
}

func expandHome(_ path: String) -> String { (path as NSString).expandingTildeInPath }

extension AppEntry {
  func mappingPaths(_ transform: (String) -> String) -> AppEntry {
    var copy = self
    copy.domain = transform(domain)
    copy.executablePath = executablePath.map(transform)
    copy.appPath = appPath.map(transform)
    return copy
  }
}

func loadLayout() -> SavedLayout? {
  guard let data = try? Data(contentsOf: layoutURL()) else { return nil }
  let decoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  guard var layout = try? decoder.decode(SavedLayout.self, from: data) else { return nil }
  layout.apps = layout.apps.map { $0.mappingPaths(expandHome) }
  return layout
}

enum LayoutError: Error { case unreadable }

func saveLayout() throws -> SavedLayout {
  let previous = loadLayout()
  let layout: SavedLayout
  if usesAllowList {
    guard let positions = MenuBarPositions.read() else { throw LayoutError.unreadable }
    layout = SavedLayout(savedAt: Date(), apps: previous?.apps ?? [], menuBar: positions)
  } else {
    layout = SavedLayout(savedAt: Date(), apps: menuBarApps().filter { !$0.positions.isEmpty }, menuBar: previous?.menuBar)
  }
  var portable = layout
  portable.apps = layout.apps.map { $0.mappingPaths(abbreviateHome) }
  let encoder = JSONEncoder()
  encoder.dateEncodingStrategy = .iso8601
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
  let target = resolvingFinalSymlinks(layoutURL())
  try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
  try encoder.encode(portable).write(to: target, options: .atomic)
  return layout
}

func summary(of layout: SavedLayout) -> String {
  usesAllowList ? "\(layout.menuBar?.count ?? 0) 個の項目" : "\(layout.apps.count) 個のアプリ"
}

func drifted(_ layout: SavedLayout) -> [AppEntry] {
  layout.apps.filter { saved in
    let current = Prefs.positions(in: saved.domain)
    return saved.positions.contains { key, value in
      guard let now = current[key] else { return true }
      return abs(now - value) > 0.5
    }
  }
}

func processAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno != ESRCH }

func waitForExit(_ pids: [pid_t], timeout: TimeInterval) -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if !pids.contains(where: processAlive) { return true }
    Thread.sleep(forTimeInterval: 0.1)
  }
  return false
}

func relaunch(_ entry: AppEntry, writing positions: [String: Double]?) {
  let pids = onMain { entry.runningInstances().map(\.processIdentifier) }
  guard !pids.isEmpty else {
    if let positions { Prefs.write(positions, to: entry.domain) }
    log("\(entry.name): 起動していないので、並びだけ書き込みました")
    return
  }

  let graceful = entry.bundleID.map { !$0.hasPrefix("com.apple.") } ?? false
  if graceful {
    onMain { entry.runningInstances().forEach { $0.terminate() } }
    guard waitForExit(pids, timeout: 8) else {
      log("\(entry.name): 終了しなかったので飛ばしました")
      return
    }
    if let positions { Prefs.write(positions, to: entry.domain) }
  } else {
    if let positions { Prefs.write(positions, to: entry.domain) }
    pids.forEach { kill($0, SIGTERM) }
    guard waitForExit(pids, timeout: 5) else {
      log("\(entry.name): 終了しなかったので飛ばしました")
      return
    }
  }

  Thread.sleep(forTimeInterval: 1.5)
  let respawned = onMain { entry.runningInstances().map(\.processIdentifier) }
  if !respawned.isEmpty {
    if graceful && positions != nil {
      respawned.forEach { kill($0, SIGTERM) }
    }
    log("\(entry.name): 起動し直しました")
    return
  }
  guard let path = entry.appPath else {
    log("\(entry.name): 自動で起動し直せませんでした。手で起動してください")
    return
  }
  let config = NSWorkspace.OpenConfiguration()
  config.activates = false
  config.addsToRecentItems = false
  NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config) { _, error in
    if let error { log("\(entry.name): 起動に失敗しました: \(error.localizedDescription)") }
  }
  log("\(entry.name): 起動し直しました")
}

func symbol(_ name: String) -> NSImage? {
  let image = NSImage(systemSymbolName: name, accessibilityDescription: "menubar-tidy")
  image?.isTemplate = true
  return image
}

func openFullDiskAccessSettings() {
  if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
    NSWorkspace.shared.open(url)
  }
}

struct HideRow: Identifiable {
  let id: String
  let name: String
  let icon: NSImage
  let note: String?
  let hidden: Bool
}

final class HideSettings: ObservableObject {
  @Published var rows: [HideRow] = []
  @Published var readable = true
  @Published var dropTarget: Bool?
  var onChange: () -> Void = {}

  func reload() {
    guard ContainerPrefs.functions != nil, let states = TrackedApps.states() else {
      readable = false
      rows = []
      return
    }
    readable = true
    let hidden = Set(Concealer.hidden)
    let concealed = Concealer.concealed
    rows = Set(states.keys).union(hidden).subtracting([ownExecutablePath]).map { id in
      var note: String?
      if states[id] == nil {
        note = "メニューバーに出ていません"
      } else if states[id] == false && !concealed.contains(id) {
        note = "システム設定でオフになっています"
      }
      return HideRow(id: id, name: TrackedApps.displayName(of: id), icon: TrackedApps.icon(of: id),
                     note: note, hidden: hidden.contains(id))
    }
    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  func setHidden(_ id: String, _ value: Bool) {
    var hidden = Set(Concealer.hidden)
    if value { hidden.insert(id) } else { hidden.remove(id) }
    Concealer.hidden = Array(hidden)
    onChange()
    reload()
  }
}

struct AppTile: View {
  let row: HideRow

  var body: some View {
    VStack(spacing: 4) {
      Image(nsImage: row.icon)
        .resizable()
        .frame(width: 36, height: 36)
        .opacity(row.note == nil ? 1 : 0.4)
      Text(row.name)
        .font(.caption)
        .lineLimit(1)
        .truncationMode(.tail)
      if let note = row.note {
        Text(note)
          .font(.caption2)
          .foregroundStyle(.secondary)
          .lineLimit(2)
          .multilineTextAlignment(.center)
      }
    }
    .frame(width: 88)
    .padding(.vertical, 6)
    .contentShape(Rectangle())
    .help(row.id)
  }
}

struct Palette: View {
  let title: String
  let hint: String
  let hides: Bool
  @ObservedObject var model: HideSettings

  var rows: [HideRow] { model.rows.filter { $0.hidden == hides } }
  var targeted: Bool { model.dropTarget == hides }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.headline)
      ZStack {
        RoundedRectangle(cornerRadius: 10)
          .fill(Color(nsColor: .controlBackgroundColor))
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(targeted ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: targeted ? 2 : 1)
        if rows.isEmpty {
          Text(hint).font(.callout).foregroundStyle(.secondary)
        }
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 4)], spacing: 4) {
            ForEach(rows) { row in
              AppTile(row: row)
                .draggable(row.id)
                .contextMenu {
                  Button(hides ? "表示に移す" : "非表示に移す") { model.setHidden(row.id, !hides) }
                }
            }
          }
          .padding(8)
        }
      }
      .frame(minHeight: 150)
      .dropDestination(for: String.self) { ids, _ in
        let moving = ids.filter { id in model.rows.contains { $0.id == id && $0.hidden != hides } }
        for id in moving { model.setHidden(id, hides) }
        return !moving.isEmpty
      } isTargeted: { on in
        if on { model.dropTarget = hides } else if model.dropTarget == hides { model.dropTarget = nil }
      }
    }
  }
}

struct HideSettingsView: View {
  @ObservedObject var model: HideSettings

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if model.readable {
        Text("アイコンをドラッグして、表示するアプリと隠すアプリを分けます。メニューバーの menubar-tidy のアイコンをクリックすると、隠したアプリを一時的に表示できます。")
          .font(.callout)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        Palette(title: "表示", hint: "ここにドラッグすると表示に戻ります", hides: false, model: model)
        Palette(title: "非表示", hint: "ここにドラッグすると隠れます", hides: true, model: model)
      } else {
        Text("「メニューバーに表示を許可」の設定を読めません")
          .font(.headline)
        Text("システム設定 > プライバシーとセキュリティ > フルディスクアクセス で、menubar-tidy(build/menubar-tidy)を許可してください。")
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        HStack {
          Button("フルディスクアクセスの設定を開く") { openFullDiskAccessSettings() }
          Button("読み直す") { model.reload() }
        }
        Spacer()
      }
    }
    .padding(16)
    .frame(minWidth: 440, minHeight: 480)
  }
}

final class Controller: NSObject, NSMenuDelegate {
  let icon: NSStatusItem
  let separator: NSStatusItem?
  let menu = NSMenu()
  var revealed = false
  var busy = false
  var signalSource: DispatchSourceSignal?
  var reapplyTimer: Timer?
  let hideSettings = HideSettings()
  var settingsWindow: NSWindow?

  override init() {
    icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    icon.autosaveName = iconAutosave
    if usesAllowList {
      separator = nil
    } else {
      let s = NSStatusBar.system.statusItem(withLength: collapsedLength)
      s.autosaveName = separatorAutosave
      s.isVisible = true
      s.button?.image = symbol("chevron.compact.left")
      separator = s
    }
    super.init()

    icon.isVisible = true
    icon.button?.target = self
    icon.button?.action = #selector(iconClicked)
    icon.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    menu.delegate = self
    menu.autoenablesItems = false
    if usesAllowList { watchForAllowList() }
    applyRevealState()
  }

  func watchForAllowList() {
    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler { [weak self] in self?.shutdown(0) }
    source.resume()
    signalSource = source

    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in
      for delay in [3.0, 10.0] {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.reapply() }
      }
    }
    reapplyTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.reapply() }
  }

  func reapply() {
    guard !revealed else { return }
    Concealer.apply(hide: true)
  }

  func applyRevealState() {
    if let separator {
      separator.length = revealed ? NSStatusItem.variableLength : collapsedLength
      icon.button?.image = symbol("line.3.horizontal.decrease.circle")
    } else {
      if !Concealer.apply(hide: !revealed) { log("「メニューバーに表示を許可」の設定を書き換えられませんでした") }
      icon.button?.image = symbol(revealed ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
    }
  }

  func shutdown(_ code: Int32) {
    if usesAllowList { Concealer.apply(hide: false) }
    exit(code)
  }

  @objc func iconClicked() {
    let event = NSApp.currentEvent
    let wantsMenu = event?.type == .rightMouseUp
      || event?.modifierFlags.contains(.control) == true
      || event?.modifierFlags.contains(.option) == true
    if wantsMenu {
      icon.menu = menu
      icon.button?.performClick(nil)
      icon.menu = nil
    } else {
      toggleReveal()
    }
  }

  @objc func toggleReveal() {
    revealed.toggle()
    applyRevealState()
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    menu.addItem(item(revealed ? "隠したアイコンをしまう" : "隠したアイコンを表示", #selector(toggleReveal)))
    menu.addItem(.separator())

    if usesAllowList {
      addAllowListItems(to: menu)
      menu.addItem(.separator())
    }
    addLayoutItems(to: menu)
    menu.addItem(.separator())
    addSpacingItems(to: menu)
    menu.addItem(.separator())
    if busy { menu.addItem(item("アプリを再起動しています…", nil)) }
    menu.addItem(item("menubar-tidy を終了", #selector(quit)))
  }

  func addLayoutItems(to menu: NSMenu) {
    let layout = loadLayout()
    menu.addItem(item("いまの並びを保存", busy ? nil : #selector(saveCurrent)))
    if usesAllowList, let saved = layout?.menuBar {
      if let current = MenuBarPositions.read() {
        let count = MenuBarPositions.drifted(from: saved, current: current).count
        let title = count == 0 ? "保存した並びに戻す(ずれはありません)" : "保存した並びに戻す(\(count) 個の項目)"
        menu.addItem(item(title, busy || count == 0 ? nil : #selector(restoreSaved)))
      } else {
        menu.addItem(item("保存した並びに戻す(並びを読めません)", nil))
      }
    } else if !usesAllowList, let layout {
      let count = drifted(layout).count
      let title = count == 0 ? "保存した並びに戻す(ずれはありません)" : "保存した並びに戻す(\(count) 個のアプリ)…"
      menu.addItem(item(title, busy || count == 0 ? nil : #selector(restoreSaved)))
      let f = DateFormatter()
      f.dateFormat = "yyyy/MM/dd HH:mm"
      menu.addItem(item("保存: \(f.string(from: layout.savedAt))", nil))
    } else {
      menu.addItem(item("保存した並びに戻す(未保存)", nil))
    }
    menu.addItem(item("保存先: \(abbreviateHome(layoutURL().path))", nil))
  }

  func addAllowListItems(to menu: NSMenu) {
    menu.addItem(item("設定…", #selector(openSettings)))
  }

  @objc func openSettings() {
    hideSettings.reload()
    if settingsWindow == nil {
      hideSettings.onChange = { [weak self] in self?.applyRevealState() }
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.title = "menubar-tidy の設定"
      window.isReleasedWhenClosed = false
      window.contentView = NSHostingView(rootView: HideSettingsView(model: hideSettings))
      window.center()
      NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) {
        [weak self] _ in self?.hideSettings.reload()
      }
      settingsWindow = window
    }
    NSApp.activate(ignoringOtherApps: true)
    settingsWindow?.makeKeyAndOrderFront(nil)
  }

  func addSpacingItems(to menu: NSMenu) {
    let spacingMenu = NSMenu()
    let current = Prefs.spacing()
    let defaultItem = item("macOS の既定", busy ? nil : #selector(setSpacing(_:)))
    defaultItem.tag = -1
    defaultItem.state = current == nil ? .on : .off
    spacingMenu.addItem(defaultItem)
    for value in spacingChoices {
      let it = item("\(value)", busy ? nil : #selector(setSpacing(_:)))
      it.tag = value
      it.state = current == value ? .on : .off
      spacingMenu.addItem(it)
    }
    if let current, !spacingChoices.contains(current) {
      let it = item("\(current)(いまの値)", nil)
      it.state = .on
      spacingMenu.addItem(it)
    }
    spacingMenu.addItem(.separator())
    spacingMenu.addItem(item("メニューバーのアプリを再起動して反映…", busy ? nil : #selector(confirmRestartAll)))
    spacingMenu.autoenablesItems = false
    let spacingItem = NSMenuItem(title: "アイコンの間隔", action: nil, keyEquivalent: "")
    spacingItem.submenu = spacingMenu
    menu.addItem(spacingItem)
  }

  func item(_ title: String, _ action: Selector?) -> NSMenuItem {
    let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
    it.target = self
    it.isEnabled = action != nil
    return it
  }

  func confirm(_ message: String, _ info: String, _ ok: String) -> Bool {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = message
    alert.informativeText = info
    alert.addButton(withTitle: ok)
    alert.addButton(withTitle: "キャンセル")
    return alert.runModal() == .alertFirstButtonReturn
  }

  @objc func saveCurrent() {
    do {
      let layout = try saveLayout()
      log("並びを保存しました(\(summary(of: layout)))")
    } catch {
      log("並びを保存できませんでした: \(error)")
    }
  }

  @objc func restoreSaved() {
    guard let layout = loadLayout() else { return }
    if usesAllowList {
      guard let saved = layout.menuBar else { return }
      if let count = MenuBarPositions.restore(saved) {
        log("保存した並びに戻しました(\(count) 個の項目)")
      } else {
        log("並びを書き戻せませんでした")
      }
      return
    }
    let targets = drifted(layout)
    guard !targets.isEmpty else { return }
    let names = targets.map { "・\($0.isSelf ? "menubar-tidy" : $0.name)" }.joined(separator: "\n")
    guard confirm("保存した並びに戻します",
                  "次のアプリを終了して起動し直します。\n\n\(names)", "戻す") else { return }
    run(targets.filter { !$0.isSelf }.map { ($0, Optional($0.positions)) }) {
      if let me = targets.first(where: \.isSelf) {
        Prefs.write(me.positions, to: me.domain)
        log("menubar-tidy 自身を起動し直します")
        self.shutdown(restartExitCode)
      }
    }
  }

  @objc func setSpacing(_ sender: NSMenuItem) {
    let value = sender.tag < 0 ? nil : sender.tag
    Prefs.setSpacing(value)
    log("アイコンの間隔を \(value.map(String.init) ?? "macOS の既定") にしました")
    confirmRestartAll()
  }

  @objc func confirmRestartAll() {
    let targets = menuBarApps().filter { !$0.isSelf }
    let names = targets.map { "・\($0.name)" }.joined(separator: "\n")
    guard confirm("間隔を反映するには、メニューバーのアプリの再起動が必要です",
                  "次のアプリを終了して起動し直します。あとでログアウトしても反映されます。\n\n\(names)",
                  "いま再起動する") else { return }
    run(targets.map { ($0, nil) }) {
      log("menubar-tidy 自身を起動し直します")
      self.shutdown(restartExitCode)
    }
  }

  func run(_ jobs: [(AppEntry, [String: Double]?)], then: @escaping () -> Void) {
    busy = true
    DispatchQueue.global(qos: .userInitiated).async {
      for (entry, positions) in jobs { relaunch(entry, writing: positions) }
      DispatchQueue.main.async {
        self.busy = false
        then()
      }
    }
  }

  @objc func quit() { shutdown(0) }
}

func printList() {
  for entry in menuBarApps() {
    print("\(entry.name)  [\(entry.domain)]")
    for (key, value) in entry.positions.sorted(by: { $0.value > $1.value }) {
      print("    \(Int(value))  \(key.dropFirst(positionPrefix.count))")
    }
  }
}

if CommandLine.arguments.contains("--list") {
  if usesAllowList {
    guard let positions = MenuBarPositions.read() else {
      print("メニューバーの並びを読めません")
      exit(1)
    }
    for (key, value) in positions.sorted(by: { $0.value > $1.value }) {
      print("\(Int(value))  \(MenuBarPositions.displayName(of: key))  [\(key)]")
    }
  } else {
    printList()
  }
  print("保存先: \(abbreviateHome(layoutURL().path))")
  exit(0)
}

if CommandLine.arguments.contains("--tracked") {
  guard let states = TrackedApps.states() else {
    print("「メニューバーに表示を許可」の設定を読めません")
    exit(1)
  }
  let concealed = Concealer.concealed
  for (id, allowed) in states.sorted(by: { $0.key < $1.key }) {
    print("\(allowed ? "on " : "off") \(concealed.contains(id) ? "*" : " ") \(id)")
  }
  exit(0)
}

if CommandLine.arguments.contains("--save") {
  do {
    let layout = try saveLayout()
    print("並びを保存しました(\(summary(of: layout))): \(abbreviateHome(layoutURL().path))")
    exit(0)
  } catch {
    print("並びを保存できませんでした: \(error)")
    exit(1)
  }
}

if CommandLine.arguments.contains("--restore") {
  guard usesAllowList else {
    print("macOS 26 以前では、メニューの「保存した並びに戻す」で戻してください")
    exit(1)
  }
  guard let saved = loadLayout()?.menuBar else {
    print("保存した並びがありません: \(abbreviateHome(layoutURL().path))")
    exit(1)
  }
  guard let count = MenuBarPositions.restore(saved) else {
    print("並びを書き戻せませんでした")
    exit(1)
  }
  print("保存した並びに戻しました(\(count) 個の項目)")
  exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = Controller()
log("起動しました")
app.run()
