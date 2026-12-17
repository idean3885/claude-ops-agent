import AppKit

let application = NSApplication.shared
let shell = ShellDelegate()
application.delegate = shell
application.setActivationPolicy(.accessory)
application.run()
