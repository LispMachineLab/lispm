// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit

final class Monitor: NSObject, NSApplicationDelegate {
    let channel = Channel()
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:540,height:360),
                          styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    let status = NSTextField(labelWithString:"Connecting…")
    let metrics = NSTextField(labelWithString:"Waiting for kernel statistics")
    let delay = NSTextField(string:"500")
    let follow = NSButton(checkboxWithTitle:"Follow events",target:nil,action:nil)
    let log = NSTextView()
    let run = NSButton(title:"Run probe",target:nil,action:nil)
    let cancel = NSButton(title:"Cancel",target:nil,action:nil)
    let testing = CommandLine.arguments.contains("--self-test")
    var next = 0
    var active = Set<Int>()
    var lines = [String]()
    func applicationDidFinishLaunching(_ notification: Notification) {
        if testing { NSLog("monitor started") }
        let menu = NSMenu()
        let app = NSMenu()
        menu.addItem(withTitle:"",action:nil,keyEquivalent:"").submenu = app
        app.addItem(withTitle:"Quit RMR Monitor",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let edit = NSMenu(title:"Edit")
        menu.addItem(withTitle:"",action:nil,keyEquivalent:"").submenu = edit
        for (title,key) in [("Cut","x"),("Copy","c"),("Paste","v"),("Select All","a")] {
            edit.addItem(withTitle:title,action:NSSelectorFromString(title=="Select All" ? "selectAll:" : title.lowercased()+":"),keyEquivalent:key)
        }
        NSApp.mainMenu = menu
        window.title = "RMR Monitor"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width:500,height:240)
        window.center()
        window.setFrameAutosaveName("org.lispm.monitor")
        run.target = self
        run.action = #selector(submit)
        run.keyEquivalent = "\r"
        run.isEnabled = false
        cancel.target = self
        cancel.action = #selector(stop)
        cancel.isEnabled = false
        follow.state = .on
        let icon = NSImageView()
        if let root = ProcessInfo.processInfo.environment["LISPM_IV_ROOT"] {
            icon.image = NSImage(contentsOfFile:root+"/desktop/icons/os9/console-32.svg")
        }
        icon.widthAnchor.constraint(equalToConstant:32).isActive = true
        let header = NSStackView(views:[icon,status,follow])
        let row = NSStackView(views:[NSTextField(labelWithString:"Delay (ms)"),delay,run,cancel])
        delay.widthAnchor.constraint(greaterThanOrEqualToConstant:80).isActive = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        log.isEditable = false
        log.isVerticallyResizable = true
        log.autoresizingMask = [.width]
        log.textContainer?.widthTracksTextView = true
        log.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        scroll.documentView = log
        let stack = NSStackView(views:[header,metrics,row,scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top:12,left:12,bottom:12,right:12)
        window.contentView = stack
        scroll.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-24).isActive = true
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(delay)
        NSApp.activate(ignoringOtherApps:true)
        guard let path = ProcessInfo.processInfo.environment["LISPM_IV_ROOT"] else {
            status.stringValue = "Launch with LispM IV"
            return
        }
        do { try channel.connect(path+"/runtime/iv/router.py") { [weak self] in self?.receive($0) } }
        catch { NSLog("%@",error.localizedDescription); status.stringValue = error.localizedDescription }
    }
    func record(_ line:String) {
        lines.append(line)
        if lines.count>256 { lines.removeFirst() }
        log.string = lines.joined(separator:"\n")
        if follow.state == .on { log.scrollToEndOfDocument(nil) }
    }
    func receive(_ event:[String:Any]) {
        if testing { NSLog("event %@, visible %d",String(describing:event),window.isVisible ? 1 : 0) }
        guard let state = event["state"] as? String else { return }
        if let stats = event["metrics"] as? [String:String] {
            metrics.stringValue = ["queued","accepted","cancelled","failed"].map { $0+" "+(stats[$0] ?? "?") }.joined(separator:"    ")
        } else if let id = event["id"] as? Int, id>0 {
            if testing && state=="success" && id==1 && window.isVisible {
                print("visible window, button, kernel result",event)
                fflush(stdout)
                NSApp.terminate(nil)
            }
            active.remove(id)
            cancel.isEnabled = !active.isEmpty
            record("#\(id)  \(state)  "+(event["elapsed_ms"].map{"\($0) ms"} ?? ""))
        } else {
            status.stringValue = "Probe kernel · "+state
            run.isEnabled = state=="online"
            if state=="disconnected" { active.removeAll(); cancel.isEnabled = false }
            record(state)
            if testing && state=="online" && next==0 {
                delay.stringValue = "120"
                run.performClick(nil)
            }
        }
    }
    @objc func submit() {
        guard let value = Int(delay.stringValue), (0...30000).contains(value) else {
            let alert = NSAlert()
            alert.messageText = "Enter a delay from 0 to 30000 milliseconds."
            alert.beginSheetModal(for:window)
            return
        }
        next += 1
        guard active.count<16, channel.post(["id":next,"op":"wait","value":value]) else { record("Queue full or disconnected"); return }
        active.insert(next)
        cancel.isEnabled = true
        record("#\(next)  submitted  \(value) ms")
    }
    @objc func stop() {
        if let id = active.max(), !channel.post(["id":id,"op":"cancel"]) { record("Cancellation unavailable") }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool { true }
}

signal(SIGPIPE,SIG_IGN)
if CommandLine.arguments.contains("--probe") {
    let channel = Channel()
    let path = ProcessInfo.processInfo.environment["LISPM_IV_ROOT"] ?? FileManager.default.currentDirectoryPath
    var completed = 0
    var times = [Double]()
    func probe() {
        if !channel.post(["op":"echo","id":completed+1,"value":42]) { exit(2) }
    }
    try channel.connect(path+"/runtime/iv/router.py") { event in
        switch event["state"] as? String {
        case "online": probe()
        case "success":
            guard let id = event["id"] as? Int, id == completed+1,
                  let elapsed = event["elapsed_ms"] as? Double else { exit(3) }
            times.append(elapsed)
            completed += 1
            if completed == 100 {
                times.sort()
                print("100 correlated echoes, broker-to-kernel ms p50",times[49],"p95",times[94],"p99",times[98])
                exit(0)
            }
            probe()
        case "starting", "stats": break
        default: print(event); exit(4)
        }
    }
    DispatchQueue.global().asyncAfter(deadline:.now()+12) { exit(5) }
    dispatchMain()
}
let app = NSApplication.shared
let delegate = Monitor()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
