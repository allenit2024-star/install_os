import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct MacOSInstallerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var vm = AppViewModel()

    var body: some Scene {
        WindowGroup("ALlenit_macos安装器") {
            ContentView()
                .environmentObject(vm)
                .frame(minWidth: 960, minHeight: 660)
                .task {
                    await vm.bootstrap()
                }
        }
        .windowStyle(.automatic)
        .defaultSize(width: 1120, height: 750)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 ALlenit_macos安装器") {
                    vm.selectedSection = .about
                }
            }
            CommandMenu("关于") {
                Button("关于 ALlenit_macos安装器...") {
                    vm.selectedSection = .about
                }
                Button("支付解锁 / 支付宝账号管理...") {
                    vm.showPaymentSheet = true
                }
                Divider()
                Button("访问 Allenit信息小站 (allenit.top)") {
                    if let url = URL(string: "https://allenit.top") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}
