import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    guard getuid() != 0 else { throw Failure("请以当前登录用户身份运行，无需 sudo。") }
    if arguments.isEmpty {
        runApp()
    } else if arguments == ["--version"] {
        print("Mac NTFS Remount 1.0.0")
    } else if arguments == ["--auto"] {
        if let target = try Storage.locked({ try Storage.load() }) {
            _ = try perform(target, automatic: true)
        }
    } else if arguments.count == 2 && arguments[0] == "--check" {
        let target = try selectTarget(arguments[1])
        print(try recover(target, using: MacSystem(), allowRemount: false))
    } else {
        throw Failure("用法  Mac NTFS Remount [--version | --check /Volumes/卷名]")
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
