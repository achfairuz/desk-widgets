import AppKit

SelfTest.runIfRequested()   // `--selftest …`: uji tanpa UI, keluar sebelum app berjalan
ScreenshotRenderer.runIfRequested()   // `--render-screenshots <folder>`: PNG per tema tanpa jendela, lalu keluar

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
