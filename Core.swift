import Foundation
import Darwin

struct Target: Codable, Equatable {
    let uuid: String  // GPT partition UUID, independent of the filesystem driver
    let name: String
    let path: String
}

struct Volume {
    let uuid: String
    let device: String
    let name: String
    let path: String
    let driver: String
    let writable: Bool
    let mediaWritable: Bool
    let external: Bool
    let whole: Bool
    let content: String
}

protocol MountSystem {
    func inspect(_ identifier: String) throws -> Volume
    func ready() throws -> Bool
    func imagesInUse(_ path: String) throws -> Bool
    func unmount(_ device: String) throws -> Bool
    func mount(_ device: String) throws -> Bool
    func occupied(_ path: String) -> Bool
    func verify(_ volume: Volume) throws
    func wait(_ seconds: Int)
}

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func validPath(_ path: String, name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.contains("/") &&
    name.rangeOfCharacter(from: .controlCharacters) == nil && path == "/Volumes/" + name
}

private func matches(_ volume: Volume, _ target: Target, device: String? = nil,
                     allowUnmounted: Bool = false) throws {
    guard UUID(uuidString: target.uuid) != nil, volume.uuid == target.uuid,
          volume.external, !volume.whole, volume.content == "Microsoft Basic Data",
          volume.device.range(of: #"^disk[0-9]+s[0-9]+\z"#, options: .regularExpression) != nil,
          device == nil || volume.device == device,
          validPath(target.path, name: target.name) else {
        throw Failure("分区身份不符。仅接受外置 GPT 数据分区。")
    }
    guard volume.mediaWritable else { throw Failure("介质本身只读，停止操作。") }
    if allowUnmounted && volume.path.isEmpty { return }
    guard target.path == volume.path, target.name == volume.name else {
        throw Failure("卷名或挂载位置已变化，请重新核对外盘。")
    }
}

private func appleReadOnly(_ v: Volume) throws {
    guard !v.writable, v.driver == "ntfs" else {
        throw Failure("仅允许重新挂载系统只读 NTFS。请检查 NTFSTool 的磁盘状态。")
    }
}

private func ensureIdle(_ path: String, _ system: MountSystem) throws {
    guard try !system.imagesInUse(path) else {
        throw Failure("外盘上的磁盘映像仍在使用。请安全推出映像后再试。")
    }
}

private func remount(_ target: Target, _ device: String, _ system: MountSystem) throws -> Volume {
    try ensureIdle(target.path, system)
    var ready = false
    for delay in [0, 2, 4, 8, 12] {
        if delay > 0 { system.wait(delay) }
        if try system.ready() { ready = true; break }
    }
    guard ready else { throw Failure("未确认 NTFSTool 就绪，保留原挂载。请检查文件系统扩展。") }

    for delay in [0, 3, 7] {
        if delay > 0 { system.wait(delay) }
        try ensureIdle(target.path, system)
        let now = try system.inspect(device)
        try matches(now, target, device: device)
        if now.writable { return now }
        try appleReadOnly(now)
        guard try system.unmount(device) else { continue }

        // Only a normal unmount performed by this run permits a mount attempt.
        for retry in 0...1 {
            if retry > 0 { system.wait(2) }
            let state = try system.inspect(device)
            try matches(state, target, device: device, allowUnmounted: true)
            if !state.path.isEmpty { return state }
            guard !system.occupied(target.path) else {
                throw Failure("原挂载点已被占用。没有创建或覆盖目录，请在磁盘工具中检查。")
            }
            if try system.mount(device) {
                let mounted = try system.inspect(device)
                try matches(mounted, target, device: device)
                return mounted
            }
        }
        throw Failure("系统未能挂回分区，请在「磁盘工具」中检查并挂载。")
    }
    throw Failure("正常卸载失败。请关闭占用外盘的应用后重试。")
}

func recover(_ target: Target, using system: MountSystem, allowRemount: Bool) throws -> String {
    guard validPath(target.path, name: target.name), UUID(uuidString: target.uuid) != nil else {
        throw Failure("选盘信息无效，请重新选择外盘。")
    }
    var volume = try system.inspect(target.path)
    try matches(volume, target)
    let device = volume.device
    var attempted = false
    if !volume.writable {
        try appleReadOnly(volume)
        guard allowRemount else { throw Failure("外盘当前只读，未尝试重新挂载。") }
        attempted = true
        volume = try remount(target, device, system)
        // Disk Arbitration can still use its pre-login driver list on the first mount.
        if !volume.writable && volume.driver == "ntfs" {
            system.wait(8)
            volume = try remount(target, device, system)
        }
    }
    try matches(volume, target, device: device)
    guard volume.driver == "ntfstool", volume.writable else {
        throw Failure("尚未获得 NTFSTool 读写挂载，请在 NTFSTool 中查看磁盘状态。")
    }
    try system.verify(volume)
    return "「\(target.name)」已通过 NTFSTool 写入和回读校验。" + (attempted ? "" : "无需重挂。")
}

private typealias DictionaryPlist = [String: Any]

private func run(_ tool: String, _ args: [String], timeout: Int = 15,
                 diagnostics: Bool = false) throws -> (Int32, Data) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = args
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = diagnostics ? pipe : nil
    var env = ProcessInfo.processInfo.environment
    env["LC_ALL"] = "C"
    env["LANG"] = "C"
    process.environment = env
    try process.run()
    let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(timeout), execute: watchdog)
    defer { watchdog.cancel() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationReason == .exit else {
        throw Failure("系统命令超时或中断，请检查外盘当前的挂载状态。")
    }
    return (process.terminationStatus, data)
}

private let diskutil = "/usr/sbin/diskutil"
private func plist(_ tool: String, _ args: [String]) throws -> DictionaryPlist {
    let (code, data) = try run(tool, args)
    guard code == 0,
          let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? DictionaryPlist
    else { throw Failure("无法读取系统磁盘信息，请确认外盘已连接。") }
    return info
}

// FSKit can report a compatibility filesystem type to diskutil. Read the
// actual kernel mount and pin the directory across the write test.
private func withRoot<T>(_ path: String, device: String,
                         body: (Int32, String, Bool) throws -> T) throws -> T {
    let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw Failure("无法访问外盘根目录，请检查可移动宗卷访问权限。") }
    defer { close(fd) }
    var fs = statfs()
    guard fstatfs(fd, &fs) == 0 else { throw Failure("无法核对文件系统。") }
    func string<Field>(_ bytes: inout Field) -> String {
        withUnsafeBytes(of: &bytes) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    guard string(&fs.f_mntfromname) == "/dev/" + device, string(&fs.f_mntonname) == path else {
        throw Failure("挂载来源或目录已经变化。")
    }
    return try body(fd, string(&fs.f_fstypename), (fs.f_flags & UInt32(MNT_RDONLY)) == 0)
}

struct MacSystem: MountSystem {
    func inspect(_ identifier: String) throws -> Volume {
        let info = try plist(diskutil, ["info", "-plist", identifier])
        guard let device = info["DeviceIdentifier"] as? String,
              info["DeviceNode"] as? String == "/dev/" + device,
              let uuid = info["DiskUUID"] as? String,
              let media = info["WritableMedia"] as? Bool,
              let whole = info["WholeDisk"] as? Bool,
              let internalDisk = info["Internal"] as? Bool,
              let content = info["Content"] as? String else {
            throw Failure("无法确认分区身份，请选择已挂载的外置 GPT 分区。")
        }
        let list = try plist(diskutil, ["list", "-plist", "external", "physical"])
        let disks = list["AllDisksAndPartitions"] as? [DictionaryPlist] ?? []
        let partitions = disks.filter { $0["Content"] as? String == "GUID_partition_scheme" }
            .flatMap { $0["Partitions"] as? [DictionaryPlist] ?? [] }
            .filter { $0["DiskUUID"] as? String == uuid }
        guard partitions.count == 1, partitions[0]["DeviceIdentifier"] as? String == device else {
            throw Failure("无法唯一确认外置物理盘上的 GPT 分区。")
        }
        let path = info["MountPoint"] as? String ?? ""
        let name = info["VolumeName"] as? String ?? ""
        var driver = "", writable = false
        if !path.isEmpty {
            guard validPath(path, name: name), let flag = info["WritableVolume"] as? Bool else {
                throw Failure("挂载目录或读写状态异常。")
            }
            (driver, writable) = try withRoot(path, device: device) { _, type, rw in
                guard flag == rw else { throw Failure("系统报告的读写状态不一致，请稍后再试。") }
                return (type, rw)
            }
        }
        return Volume(uuid: uuid, device: device, name: name, path: path, driver: driver,
                      writable: writable, mediaWritable: media, external: !internalDisk,
                      whole: whole, content: content)
    }

    func ready() throws -> Bool {
        // Dry run with a nonexistent device only. Unknown diagnostics fail closed.
        let missing = "/dev/ntfs-remount-absent-" + UUID().uuidString
        guard !occupied(missing) else { return false }
        let (_, data) = try run("/sbin/mount", ["-d", "-v", "-F", "-t", "ntfstool",
                                                missing, "/private/tmp"], timeout: 8, diagnostics: true)
        return String(decoding: data, as: UTF8.self).contains("Probing resource:")
    }

    func imagesInUse(_ path: String) throws -> Bool {
        let result = try plist("/usr/bin/hdiutil", ["info", "-plist"])
        guard let images = result["images"] as? [DictionaryPlist] else {
            throw Failure("无法确认磁盘映像使用状态。")
        }
        return images.contains { image in
            guard let source = image["image-path"] as? String else { return true }
            let url = URL(fileURLWithPath: source).resolvingSymlinksInPath()
            return [source, url.path].contains { $0 == path || $0.hasPrefix(path + "/") }
        }
    }

    func occupied(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 || errno != ENOENT
    }
    func unmount(_ device: String) throws -> Bool {
        try run(diskutil, ["unmount", device], timeout: 60).0 == 0
    }
    func mount(_ device: String) throws -> Bool {
        try run(diskutil, ["mount", device], timeout: 90).0 == 0
    }
    func wait(_ seconds: Int) { Thread.sleep(forTimeInterval: TimeInterval(seconds)) }

    func verify(_ volume: Volume) throws {
        try withRoot(volume.path, device: volume.device) { root, driver, writable in
            guard driver == "ntfstool", writable else { throw Failure("读写挂载已变化。") }
            let name = ".ntfs-remount-" + UUID().uuidString
            let fd = openat(root, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Failure("无法创建测试文件，请检查剩余空间和外盘根目录权限。") }
            let data = Array(UUID().uuidString.utf8)
            var check = [UInt8](repeating: 0, count: data.count)
            let ok = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } == data.count
                && fsync(fd) == 0
                && check.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) } == data.count
                && check == data
            let closed = close(fd) == 0
            guard unlinkat(root, name, 0) == 0 else {
                throw Failure("无法清理本次写入的测试文件，请检查外盘上的 " + name)
            }
            guard ok && closed else { throw Failure("写入、同步或回读校验失败。") }
        }
    }
}

func selectTarget(_ path: String) throws -> Target {
    let name = (path as NSString).lastPathComponent
    guard validPath(path, name: name) else { throw Failure("请选择 /Volumes 下的外盘根目录。") }
    let v = try MacSystem().inspect(path)
    let target = Target(uuid: v.uuid, name: name, path: path)
    try matches(v, target)
    guard v.driver == "ntfs" || v.driver == "ntfstool" else {
        throw Failure("仅支持系统 NTFS 与 NTFSTool 挂载的分区。")
    }
    return target
}

struct Storage {
    private static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Mac NTFS Remount", isDirectory: true)
    private static func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
    private static func read(_ name: String) throws -> Data? {
        let url = file(name)
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if errno == ENOENT { return nil }
            throw Failure("无法读取本地设置。")
        }
        guard st.st_uid == getuid(), (st.st_mode & S_IFMT) == S_IFREG,
              st.st_nlink == 1, st.st_size <= 65536 else { throw Failure("本地设置文件异常。") }
        return try Data(contentsOf: url)
    }
    static func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var st = stat()
        guard lstat(dir.path, &st) == 0, st.st_uid == getuid(), (st.st_mode & S_IFMT) == S_IFDIR,
              (st.st_mode & 0o077) == 0 else { throw Failure("请核对用户设置目录的权限。") }
        let fd = open(file("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("无法打开检查锁。") }
        defer { close(fd) }
        for _ in 0..<20 {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return try body() }
            guard errno == EWOULDBLOCK else { throw Failure("无法锁定设置。") }
            usleep(100_000)
        }
        throw Failure("检查正在进行，请稍后再试。")
    }

    static func load() throws -> Target? {
        guard let data = try read("target.json") else { return nil }
        return try JSONDecoder().decode(Target.self, from: data)
    }
    static func save(_ target: Target?) throws {
        if let target {
            try JSONEncoder().encode(target).write(to: file("target.json"), options: .atomic)
        } else if try read("target.json") != nil {
            try FileManager.default.removeItem(at: file("target.json"))
        }
        for name in ["last-check.txt", "last-attempt"] { _ = unlink(file(name).path) }
    }
    static func status() -> String {
        guard let data = try? read("last-check.txt") else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
    static func note(_ message: String) {
        try? Data((Date().formatted() + "  " + message).utf8)
            .write(to: file("last-check.txt"), options: .atomic)
    }

    // StartOnMount can fire on our own mount. Persist a per-boot guard before
    // changing anything. A subsequent manual request is always allowed.
    static func begin(_ target: Target, automatic: Bool) throws {
        let (code, data) = try run("/usr/sbin/sysctl", ["-n", "kern.bootsessionuuid"], timeout: 5)
        guard code == 0, !data.isEmpty else { throw Failure("无法读取启动标识。") }
        let key = data + Data(target.uuid.utf8)
        let url = file("last-attempt")
        if automatic, try read("last-attempt") == key,
           let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           (0..<180).contains(-date.timeIntervalSinceNow) {
            throw Failure("刚尝试过重挂，已暂停重复操作。解除占用后可手动检查。")
        }
        try key.write(to: url, options: .atomic)
    }
    static func clearAttempt() { _ = unlink(file("last-attempt").path) }
}

func perform(_ target: Target, automatic: Bool) throws -> String {
    try Storage.locked {
        if automatic {
            guard try Storage.load() == target else { return "选盘设置已变化。" }
            guard MacSystem().occupied(target.path) else { return "等待接入已选择的外盘。" }
        }
        do {
            let system = MacSystem()
            let initial = try system.inspect(target.path)
            try matches(initial, target)
            if !initial.writable {
                try appleReadOnly(initial)
                try Storage.begin(target, automatic: automatic)
            }
            Storage.note("正在检查「\(target.name)」，请勿拔出。")
            let result = try recover(target, using: system, allowRemount: !initial.writable)
            Storage.clearAttempt()
            Storage.note(result)
            return result
        } catch {
            Storage.note(error.localizedDescription)
            throw error
        }
    }
}
