// Nook Monitor: Nook 이 필요한 동안만 띄우는 점유율 측정 프로세스 (#1562). 필요한 macOS 권한은 없다.
import NookModules
import NookMonitorKit

ModuleRemoval.runIfRequested(.monitor)

MonitorApp(MonitorArguments(CommandLine.arguments)).run()
