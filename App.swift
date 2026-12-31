import AppKit
import Foundation

private struct AppFailure: LocalizedError {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

private struct LoginState: Equatable {
    let target: Target?
    let installed: Bool
    let loaded: Bool
    let running: Bool
}

private enum LoginAgent {
    static let label = "io.github.n-114-cloud.mac-ntfs-remount"
    private static let domain = "gui/\(getuid())"
    private static let service = "\(domain)/\(label)"
    private static let home = FileManager.default.homeDirectoryForCurrentUser
    private static let directory = home.appendingPathComponent("Library/LaunchAgents")
    private static let file = directory.appendingPathComponent(label + ".plist")
    private static let conflict = AppFailure("同名登录项的来源或路径不符，未对它进行操作。请从原安装位置打开应用，核对 ~/Library/LaunchAgents 下的同名文件。")

    private static func configuration() throws -> [String: Any] {
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        let parent = bundle.deletingLastPathComponent().path
        guard Bundle.main.bundleIdentifier == label, bundle.pathExtension == "app",
              parent == "/Applications" || parent == home.appendingPathComponent("Applications").path,
              let exe = Bundle.main.executableURL, exe.resolvingSymlinksInPath().path == exe.path,
              exe.deletingLastPathComponent().path == bundle.appendingPathComponent("Contents/MacOS").path,
              !exe.path.contains(where: { $0.isNewline }),
              FileManager.default.isExecutableFile(atPath: exe.path) else {
            throw AppFailure("请先将应用直接放在「应用程序」或个人目录的 Applications 文件夹中，再从那里打开。")
        }
        return ["Label": label, "ProgramArguments": [exe.path, "--auto"],
                "RunAtLoad": true, "StartOnMount": true, "ThrottleInterval": 15,
                "ProcessType": "Background"]
    }

    private static func launchctl(_ arguments: String...) throws -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let result = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if arguments.first == "print", process.terminationStatus == 113 { return nil }
        guard process.terminationStatus == 0 else {
            throw AppFailure("登录项操作失败（\(process.terminationStatus)）。\n\(result.prefix(400))")
        }
        return result
    }

    // Refuse links, shared writable locations and files created by another account.
    private static func exists(_ url: URL, directory: Bool) throws -> Bool {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            if errno == ENOENT { return false }
            throw conflict
        }
        guard st.st_uid == getuid(), st.st_mode & 0o022 == 0,
              (st.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG),
              directory || (st.st_nlink == 1 && st.st_size <= 65536),
              url.resolvingSymlinksInPath().path == url.path else { throw conflict }
        return true
    }

    // Caller holds Storage.locked. A matching label by itself proves no ownership.
    private static func inspect() throws -> LoginState {
        let installed = try exists(directory, directory: true) && exists(file, directory: false)
        if installed {
            let actual = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
            let expected = try configuration()
            guard (actual as? NSDictionary)?.isEqual(to: expected) == true else { throw conflict }
        }
        let listing = try launchctl("print", service)
        var running = false
        if let listing {
            let lines = listing.components(separatedBy: "\n")
            guard installed, let path = Bundle.main.executableURL?.path,
                  lines.contains("\tpath = " + file.path),
                  lines.contains("\tprogram = " + path),
                  listing.contains("\targuments = {\n\t\t\(path)\n\t\t--auto\n\t}") else { throw conflict }
            running = lines.contains { $0.hasPrefix("\tpid = ") }
        }
        return try LoginState(target: Storage.load(), installed: installed,
                              loaded: listing != nil, running: running)
    }

    static func current() throws -> LoginState { try Storage.locked { try inspect() } }

    private static func writeFile(_ data: Data) throws {
        if try !exists(directory, directory: true) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        guard try exists(directory, directory: true) else { throw conflict }
        let tmp = directory.appendingPathComponent(".\(label).\(UUID().uuidString).tmp")
        try data.write(to: tmp, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard chmod(tmp.path, 0o600) == 0, link(tmp.path, file.path) == 0 else {
            throw AppFailure("无法安全写入登录项。请检查文件权限及是否有同名配置。")
        }
    }

    private static func removeMatching(_ data: Data) throws {
        guard try exists(directory, directory: true), try exists(file, directory: false),
              try Data(contentsOf: file) == data else { throw conflict }
        try FileManager.default.removeItem(at: file)
    }

    static func enable(_ target: Target, previous: LoginState) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: configuration(), format: .xml, options: 0)
        try Storage.locked {
            guard try inspect() == previous, !previous.installed, !previous.loaded else { throw conflict }
            guard try selectTarget(target.path) == target else { throw AppFailure("外盘身份有变化，请重新选择。") }
            try Storage.save(target)
            do {
                try writeFile(data)
                do { _ = try launchctl("bootstrap", domain, file.path) }
                catch {
                    if let current = try? inspect(), current.loaded, current.target == target { return }
                    try removeMatching(data)
                    throw error
                }
            } catch {
                try Storage.save(previous.target)
                throw error
            }
        }
    }

    static func reload(_ previous: LoginState) throws {
        try Storage.locked {
            guard try inspect() == previous, previous.installed,
                  !previous.loaded, previous.target != nil else { throw conflict }
            _ = try launchctl("bootstrap", domain, file.path)
        }
    }

    static func disable(previous: LoginState) throws {
        try Storage.locked {
            let state = try inspect()
            guard state == previous, state.installed else { throw conflict }
            guard !state.running else { throw AppFailure("登录检查正在运行，请稍后重试。") }
            let backup = try Data(contentsOf: file)
            if state.loaded { _ = try launchctl("bootout", service) }
            do {
                try removeMatching(backup)
                do { try Storage.save(nil) }
                catch { try writeFile(backup); throw error }
            } catch {
                if state.loaded, let restored = try? inspect(), restored.installed, !restored.loaded {
                    _ = try launchctl("bootstrap", domain, file.path)
                }
                throw error
            }
        }
    }
}

private func checkManually(_ target: Target) throws -> String {
    try perform(target, automatic: false)
}

private final class AppController: NSObject, NSApplicationDelegate {
    private let queue = DispatchQueue(label: LoginAgent.label + ".ui-worker")
    private var busy = false
    private let restriction = "免费使用许可 1.0 · 禁止 Claude 及其用户使用"

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let instance = NSRunningApplication.runningApplications(withBundleIdentifier: LoginAgent.label)
            .first(where: { $0.processIdentifier != getpid() && $0.activationPolicy == .regular }) {
            instance.activate(options: [])
            NSApp.terminate(nil)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        overview()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        busy ? .terminateCancel : .terminateNow
    }

    @discardableResult
    private func alert(_ title: String, _ text: String, _ buttons: [String] = ["好"]) -> Int {
        let box = NSAlert()
        box.messageText = title
        box.informativeText = text
        for button in buttons { box.addButton(withTitle: button) }
        if buttons.count > 1 { box.buttons.last?.keyEquivalent = "\u{1b}" }
        return box.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    private func work<T>(_ title: String, showingStatus: Bool = false,
                         task: @escaping () throws -> T, done: @escaping (T) -> Void) {
        guard !busy else { return }
        busy = true
        let progress = NSAlert()
        progress.messageText = title
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 300, height: 16))
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        progress.accessoryView = spinner
        progress.addButton(withTitle: "请稍候").isEnabled = false
        progress.layout()
        progress.window.center()
        progress.window.makeKeyAndOrderFront(nil)
        queue.async {
            let result = Result { try task() }
            DispatchQueue.main.async {
                progress.window.orderOut(nil)
                self.busy = false
                switch result {
                case .success(let value): done(value)
                case .failure(let error):
                    if showingStatus {
                        let choice = self.alert("暂时无法读取登录项状态", error.localizedDescription, ["重新读取", "关闭"])
                        if choice == 0 { self.overview() } else { NSApp.terminate(nil) }
                    } else {
                        self.alert("未能完成操作", error.localizedDescription)
                        self.overview()
                    }
                }
            }
        }
    }

    private func identity(_ t: Target) -> String { "\(t.name)\n\(t.path)\n分区 UUID  \(t.uuid)" }

    private func overview() {
        work("正在读取外盘检查状态…", showingStatus: true, task: {
            do { return (try LoginAgent.current(), Storage.status()) }
            catch {
                let status = Storage.status()
                let recent = status.isEmpty ? "暂无记录" : String(status.prefix(500))
                throw AppFailure("\(error.localizedDescription)\n\n若后台检查正在运行，请稍后重新读取。\n\n最近状态\n\(recent)\n\n禁止 Claude 及其用户使用")
            }
        }) { state, status in
            let mode = state.loaded ? "已启用" : (state.installed ? "已安装，当前未加载" : "未启用")
            let detail = state.target.map(self.identity) ?? "尚未选择外盘"
            let report = status.isEmpty ? "暂无记录" : String(status.prefix(500))
            var buttons = [String]()
            if state.installed {
                if state.target != nil {
                    buttons.append("立即检查")
                    if !state.loaded { buttons.append("重新加载登录项") }
                }
                buttons.append("停用并移除登录项…")
            } else { buttons.append("选择外盘…") }
            buttons.append("关闭")
            let chosen = self.alert("自动检查\(mode)", "\(detail)\n\n最近状态\n\(report)\n\n\(self.restriction)", buttons)
            guard buttons.indices.contains(chosen) else { NSApp.terminate(nil); return }
            switch buttons[chosen] {
            case "选择外盘…": self.choose(state)
            case "立即检查": if let target = state.target { self.manual(target) }
            case "重新加载登录项":
                self.work("正在加载登录项…", task: { try LoginAgent.reload(state) }) { self.enabled() }
            case "停用并移除登录项…": self.remove(state)
            default: NSApp.terminate(nil)
            }
        }
    }

    private func choose(_ state: LoginState) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.resolvesAliases = false
        panel.message = "请选择已挂载的 NTFS 外盘根目录。"
        panel.prompt = "核对外盘"
        guard panel.runModal() == .OK, let url = panel.url else { overview(); return }
        work("正在核对外盘身份…", task: { try selectTarget(url.path) }) { target in
            let info = self.identity(target) + "\n\n登录或接入磁盘时，仅检查这个分区。若它处于只读状态，程序将尝试正常卸载再挂载。请先保存文件并关闭占用外盘的应用。需要已启用的 NTFS 读写驱动。\n\n" + self.restriction
            switch self.alert("确认要检查的外盘", info, ["启用自动检查", "仅检查这次", "取消"]) {
            case 0:
                self.work("正在安装当前用户的登录项…", task: {
                    try LoginAgent.enable(target, previous: state)
                }) { self.enabled() }
            case 1: self.manual(target)
            default: self.overview()
            }
        }
    }

    private func enabled() {
        let text = "已为当前用户加载登录项。首次检查将在后台执行。再次打开此应用可查看结果、手动检查或停用。请保留应用的当前位置和文件名。"
        if alert("已启用自动检查", text, ["查看状态", "关闭"]) == 0 { overview() }
        else { NSApp.terminate(nil) }
    }

    private func manual(_ target: Target) {
        work("正在检查外盘，请勿拔出…", task: { try checkManually(target) }) { report in
            self.alert("检查结果", report)
            self.overview()
        }
    }

    private func remove(_ state: LoginState) {
        let text = "将移除当前用户的自动检查登录项和选盘设置。外盘及其文件保持原样。\n\n如需更换外盘，停用后可以重新选择。"
        guard alert("停用自动检查？", text, ["确认停用", "取消"]) == 0 else { overview(); return }
        work("正在移除登录项…", task: { try LoginAgent.disable(previous: state) }) { self.overview() }
    }
}

func runApp() {
    let app = NSApplication.shared
    let delegate = AppController()
    app.setActivationPolicy(.regular)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
