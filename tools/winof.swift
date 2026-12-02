import CoreGraphics
import Foundation
let pid = Int32(CommandLine.arguments[1])!
let l = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as! [[String: Any]]
for w in l where (w["kCGWindowOwnerPID"] as? Int32) == pid {
    if let b = w["kCGWindowBounds"] as? NSDictionary, let h = b["Height"] as? NSNumber, h.doubleValue > 500 { print(w["kCGWindowNumber"]!); break }
}
