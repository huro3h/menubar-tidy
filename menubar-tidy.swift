import AppKit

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

func saveLayout() throws -> SavedLayout {
  let layout = SavedLayout(savedAt: Date(), apps: menuBarApps().filter { !$0.positions.isEmpty })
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

final class Controller: NSObject, NSMenuDelegate {
  let icon: NSStatusItem
  let separator: NSStatusItem
  let menu = NSMenu()
  var revealed = false
  var busy = false

  override init() {
    icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    icon.autosaveName = iconAutosave
    separator = NSStatusBar.system.statusItem(withLength: collapsedLength)
    separator.autosaveName = separatorAutosave
    super.init()

    icon.isVisible = true
    separator.isVisible = true
    icon.button?.image = symbol("line.3.horizontal.decrease.circle")
    icon.button?.target = self
    icon.button?.action = #selector(iconClicked)
    icon.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    separator.button?.image = symbol("chevron.compact.left")
    menu.delegate = self
    menu.autoenablesItems = false
    applyRevealState()
  }

  func applyRevealState() {
    separator.length = revealed ? NSStatusItem.variableLength : collapsedLength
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

    let layout = loadLayout()
    menu.addItem(item("いまの並びを保存", busy ? nil : #selector(saveCurrent)))
    if let layout {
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
    menu.addItem(.separator())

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

    menu.addItem(.separator())
    if busy { menu.addItem(item("アプリを再起動しています…", nil)) }
    menu.addItem(item("menubar-tidy を終了", #selector(quit)))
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
      log("並びを保存しました(\(layout.apps.count) 個のアプリ)")
    } catch {
      log("並びを保存できませんでした: \(error)")
    }
  }

  @objc func restoreSaved() {
    guard let layout = loadLayout() else { return }
    let targets = drifted(layout)
    guard !targets.isEmpty else { return }
    let names = targets.map { "・\($0.isSelf ? "menubar-tidy" : $0.name)" }.joined(separator: "\n")
    guard confirm("保存した並びに戻します",
                  "次のアプリを終了して起動し直します。\n\n\(names)", "戻す") else { return }
    run(targets.filter { !$0.isSelf }.map { ($0, Optional($0.positions)) }) {
      if let me = targets.first(where: \.isSelf) {
        Prefs.write(me.positions, to: me.domain)
        log("menubar-tidy 自身を起動し直します")
        exit(restartExitCode)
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
      exit(restartExitCode)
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

  @objc func quit() { exit(0) }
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
  printList()
  print("保存先: \(abbreviateHome(layoutURL().path))")
  exit(0)
}

if CommandLine.arguments.contains("--save") {
  do {
    let layout = try saveLayout()
    print("並びを保存しました(\(layout.apps.count) 個のアプリ): \(abbreviateHome(layoutURL().path))")
    exit(0)
  } catch {
    print("並びを保存できませんでした: \(error)")
    exit(1)
  }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = Controller()
log("起動しました")
app.run()
