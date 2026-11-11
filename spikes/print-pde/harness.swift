import AppKit
// Öffnet den Druckdialog für eine Warteschlange (ohne zu drucken), liest die Fensterstruktur aus
// (insbesondere die Auswahlliste der Panels) und beendet sich.
setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let name = CommandLine.arguments.dropFirst().first ?? "MeinFaxProbe"
let info = NSPrintInfo.shared.copy() as! NSPrintInfo
guard let printer = NSPrinter(name: name) else { print("Drucker \(name) nicht gefunden"); exit(2) }
info.printer = printer
let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 700))
tv.string = "MeinFax Probe"
let op = NSPrintOperation(view: tv, printInfo: info)
op.showsPrintPanel = true
op.showsProgressPanel = false

func walk(_ v: NSView, depth: Int, out: inout [String]) {
    if v.isHiddenOrHasHiddenAncestor { return }
    if let p = v as? NSPopUpButton { out.append("POPUP sichtbar gewählt='\(p.titleOfSelectedItem ?? "-")' items=\(p.itemTitles)") }
    for s in v.subviews { walk(s, depth: depth + 1, out: &out) }
}

func report(_ label: String) {
    print("--- \(label): Fenster=\(NSApp.windows.count)")
    for w in NSApp.windows {
        print("window \(type(of: w)) title='\(w.title)' visible=\(w.isVisible) frame=\(w.frame)")
        var out: [String] = []
        if let c = w.contentView { walk(c, depth: 0, out: &out) }
        for line in out.prefix(40) { print("   \(line)") }
    }
}

let t1 = Timer(timeInterval: 5, repeats: false) { _ in report("nach 5 s") }
let t2 = Timer(timeInterval: 8, repeats: false) { _ in print("Ende"); exit(0) }
RunLoop.main.add(t1, forMode: .common)
RunLoop.main.add(t2, forMode: .common)
DispatchQueue.main.async {
    app.activate(ignoringOtherApps: true)
    let ok = op.run()
    print("run -> \(ok)")
    exit(0)
}
app.run()
