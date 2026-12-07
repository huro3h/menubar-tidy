import AppKit

func attr(_ e: AXUIElement, _ k: String) -> AnyObject? {
  var v: AnyObject?
  AXUIElementCopyAttributeValue(e, k as CFString, &v)
  return v
}

var rows: [(Double, String)] = []
for app in NSWorkspace.shared.runningApplications {
  let e = AXUIElementCreateApplication(app.processIdentifier)
  guard let bar = attr(e, "AXExtrasMenuBar") else { continue }
  for k in attr(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(k, kAXPositionAttribute) { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(k, kAXSizeAttribute) { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    rows.append((p.x, "\(Int(p.x))+\(Int(s.width)) \(app.localizedName ?? "?")"))
  }
}
print(rows.sorted { $0.0 < $1.0 }.map { $0.1 }.joined(separator: "\n"))
