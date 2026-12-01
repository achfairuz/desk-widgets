import AppKit

SelfTest.runIfRequested()   // `--selftest …`: uji tanpa UI, keluar sebelum app berjalan

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
