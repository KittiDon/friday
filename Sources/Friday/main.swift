import AppKit

// Friday lives in the menu bar only: no Dock icon, no main window.
let application = NSApplication.shared
application.setActivationPolicy(.accessory)

// Top-level code is not MainActor-isolated under the Swift 5 language mode, but
// it does run on the main thread, so stating that is accurate rather than a
// workaround. The binding stays global on purpose: NSApplication.delegate is a
// weak reference, and a local would be released immediately.
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.run()
