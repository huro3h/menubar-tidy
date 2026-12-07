import AppKit

func attr(_ e: AXUIElement, _ k: String) -> AnyObject? {
  var v: AnyObject?
  AXUIElementCopyAttributeValue(e, k as CFString, &v)
  return v
}

guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.executableURL?.lastPathComponent == "menubar-tidy" }),
      let bar = attr(AXUIElementCreateApplication(app.processIdentifier), "AXExtrasMenuBar"),
      let items = attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] else {
  print("menubar-tidy の項目が見つかりません")
  exit(1)
}
let icon = items.min { a, b in
  var sa = CGSize.zero, sb = CGSize.zero
  if let v = attr(a, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &sa) }
  if let v = attr(b, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &sb) }
  return sa.width < sb.width
}!
print(AXUIElementPerformAction(icon, kAXPressAction as CFString) == .success ? "押しました" : "押せませんでした")
