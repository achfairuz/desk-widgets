import Foundation

// Test driver for Sources/RelayCore.swift (compiled by tests/test_relay.py). The "transport" is stdin/stdout:
//   in : {"from": "phone-…", "text": "<envelope>"}  or  {"notify": [ … ]}
//   out: {"to": "…", "text": "<envelope>"} per published message, then {"done": true|false}
// Arguments: <mobile-devices.json> <server port> <seen file>

@main
struct Driver {
    static func main() {
        let args = CommandLine.arguments
        let port = Int(args[2])
        let lock = NSLock()
        func emit(_ o: [String: Any]) {
            lock.lock()
            defer { lock.unlock() }
            print(String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self))
            fflush(stdout)
        }
        let engine = RelayEngine(devices: { RelayWire.deviceKeys(URL(fileURLWithPath: args[1])) },
                                 forward: RelayEngine.httpForward(port: { port }),
                                 publish: { emit(["to": $0, "text": $1]) },
                                 seenURL: URL(fileURLWithPath: args[3]))
        while let line = readLine() {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            if let actions = o["notify"] as? [[String: Any]] {
                engine.notify(actions)
                emit(["done": true])
                continue
            }
            let wait = DispatchSemaphore(value: 0)
            var accepted = false
            engine.receive(from: o["from"] as? String ?? "", text: o["text"] as? String ?? "") { accepted = $0; wait.signal() }
            wait.wait()
            emit(["done": accepted])
        }
    }
}
