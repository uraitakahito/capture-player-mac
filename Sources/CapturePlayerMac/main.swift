import AppKit
import PlayerKit

// Capture Player for Mac の入口。中身は PlayerKit の AppDelegate に在る。
let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
