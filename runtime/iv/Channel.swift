// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
// A bounded line-oriented adapter. Never read pipes on the AppKit thread.
final class Channel {
    let process = Process()
    let input = Pipe(), output = Pipe()
    let sender = DispatchQueue(label: "org.lispm.send")
    let slots = DispatchSemaphore(value: 32)
    func connect(_ script: String, receive: @escaping ([String:Any])->Void) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I",script]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        DispatchQueue.global(qos: .utility).async { [self] in
            var pending = Data()
            let reader = output.fileHandleForReading
            defer {
                reader.closeFile()
                DispatchQueue.main.async { receive(["state":"disconnected"]) }
            }
            while true {
                let block = reader.availableData
                if block.isEmpty { return }
                pending.append(block)
                while let end = pending.firstIndex(of:10) {
                    guard let event = try? JSONSerialization.jsonObject(with: pending[..<end]) as? [String:Any] else { return }
                    pending.removeSubrange(...end)
                    DispatchQueue.main.sync { receive(event) }
                }
                if pending.count > 8192 { return }
            }
        }
    }
    func post(_ event: [String:Any]) -> Bool {
        guard process.isRunning, var data = try? JSONSerialization.data(withJSONObject:event),
              slots.wait(timeout:.now()) == .success else { return false }
        data.append(10)
        let frame = data
        sender.async { [self] in
            defer { slots.signal() }
            do { try input.fileHandleForWriting.write(contentsOf:frame) }
            catch { NSLog("RMR channel %@",error.localizedDescription) }
        }
        return true
    }
}

