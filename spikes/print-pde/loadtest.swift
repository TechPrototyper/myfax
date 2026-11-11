import Foundation
let path = NSString(string: "~/Library/Printers/MeinFaxProbe/Probe.plugin").expandingTildeInPath
guard let b = Bundle(path: path) else { print("Bundle nicht gefunden"); exit(1) }
var err: NSError?
let ok = (try? b.loadAndReturnError()) != nil
print("load ok=\(ok) principalClass=\(String(describing: b.principalClass))")
if let cls = b.principalClass as? NSObject.Type { _ = cls.init(); print("instanziiert") }
