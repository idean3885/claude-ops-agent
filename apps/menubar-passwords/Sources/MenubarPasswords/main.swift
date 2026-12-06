import AppKit

if let exitCode = MeasureCommand.runIfRequested(CommandLine.arguments) {
    exit(exitCode)
}

let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.accessory)
application.mainMenu = EditMenu.make()
application.run()
