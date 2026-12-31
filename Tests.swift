import Foundation
import Darwin

// Synthetic snapshots only. This harness never constructs a MacSystem.
private let sample = Target(uuid: "AAAA1111-BBBB-4CCC-8DDD-EEEE00000001",
                            name: "QA Disk Ω", path: "/Volumes/QA Disk Ω")
private let otherID = "AAAA1111-BBBB-4CCC-8DDD-EEEE00000002"
private let deviceID = "disk77s3"

private func volume(uuid: String = sample.uuid, device: String = deviceID,
                    name: String = sample.name, path: String = sample.path,
                    driver: String = "ntfs", writable: Bool = false,
                    mediaWritable: Bool = true, external: Bool = true,
                    whole: Bool = false, content: String = "Microsoft Basic Data") -> Volume {
    Volume(uuid: uuid, device: device, name: name, path: path, driver: driver,
           writable: writable, mediaWritable: mediaWritable, external: external,
           whole: whole, content: content)
}

private let apple = volume()
private let detached = volume(path: "", driver: "")
private let writable = volume(driver: "ntfstool", writable: true)
private let protected = volume(driver: "ntfstool")

private struct Mismatch: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

private func check(_ condition: Bool, _ reason: String) throws {
    if !condition { throw Mismatch(reason) }
}

private enum Action { case unmount, mount, verify }

private final class Fake: MountSystem {
    var snapshots: [Volume]
    var actions: [Action] = []
    var queries: [String] = []
    var delays: [Int] = []
    var probes = 0
    var imageChecks = 0
    var readyAfter = 0
    var imageAtCheck: Int?
    var busyAttempts = 0
    var failedMounts = 0
    var blocked = false
    var failWrite = false
    var checkedPaths: [String] = []

    init(_ snapshots: [Volume]) { self.snapshots = snapshots }

    func inspect(_ identifier: String) throws -> Volume {
        try check(identifier == (queries.isEmpty ? sample.path : deviceID),
                  "Unexpected lookup: \(identifier)")
        queries.append(identifier)
        try check(!snapshots.isEmpty, "Extra inspection or retry")
        return snapshots.removeFirst()
    }

    func ready() throws -> Bool {
        probes += 1
        try check(probes <= 12, "Unbounded readiness polling")
        return probes > readyAfter
    }

    func imagesInUse(_ path: String) throws -> Bool {
        try check(path == sample.path, "Checked images on wrong volume")
        imageChecks += 1
        return imageAtCheck == imageChecks
    }

    func occupied(_ path: String) -> Bool {
        checkedPaths.append(path)
        return blocked
    }

    func unmount(_ device: String) throws -> Bool {
        try check(device == deviceID, "Wrong unmount device")
        actions.append(.unmount)
        if busyAttempts > 0 { busyAttempts -= 1; return false }
        return true
    }

    func mount(_ device: String) throws -> Bool {
        try check(device == deviceID, "Wrong mount device")
        try check(checkedPaths.last == sample.path, "Missing destination check")
        actions.append(.mount)
        if failedMounts > 0 { failedMounts -= 1; return false }
        return true
    }

    func verify(_ volume: Volume) throws {
        actions.append(.verify)
        try check(volume.uuid == sample.uuid && volume.device == deviceID &&
                  volume.path == sample.path && volume.driver == "ntfstool" && volume.writable,
                  "Unexpected write target")
        if failWrite { throw Failure("Simulated write failure") }
    }

    func wait(_ seconds: Int) { delays.append(seconds) }
}

// A rejection in the wrong phase is a test failure too.
private func expect(_ system: Fake, _ actions: [Action] = [],
                    success: Bool = false, allow: Bool = true, target: Target = sample) throws {
    do {
        _ = try recover(target, using: system, allowRemount: allow)
        try check(success, "Unexpected success")
    } catch let failure as Failure {
        if success { throw failure }
    }
    try check(system.snapshots.isEmpty, "Stopped too early: \(system.snapshots.count) snapshots left")
    try check(system.actions == actions, "Expected \(actions), got \(system.actions)")
}

@main
struct OfflineTests {
    static func main() {
        var total = 0, failed = 0
        func test(_ name: String, _ body: () throws -> Void) {
            total += 1
            do {
                try body()
                print("PASS \(name)")
            } catch {
                failed += 1
                print("FAIL \(name): \(error)")
            }
        }

        test("writable volume is verified without remounting") {
            let s = Fake([writable])
            try expect(s, [.verify], success: true, allow: false)
            try check(s.probes == 0 && s.delays.isEmpty, "Unnecessary driver polling")
        }
        test("normal recovery tolerates a delayed extension") {
            let s = Fake([apple, apple, detached, writable])
            s.readyAfter = 2
            try expect(s, [.unmount, .mount, .verify], success: true)
            try check(s.probes == 3 && !s.delays.isEmpty, "Readiness was not awaited")
        }
        test("invalid target rejected before any lookup") {
            for name in ["", ".", "..", "x/y", "x\ny"] {
                try expect(Fake([]), target: Target(uuid: sample.uuid, name: name, path: "/Volumes/" + name))
            }
            try expect(Fake([]), target: Target(uuid: "bad", name: sample.name, path: sample.path))
            try expect(Fake([]), target: Target(uuid: sample.uuid, name: sample.name, path: "/tmp/QA"))
        }
        test("partition identity and media policy") {
            for v in [volume(uuid: otherID), volume(device: "disk77"), volume(device: "disk77s3\n"),
                      volume(external: false), volume(whole: true), volume(content: "EFI"),
                      volume(mediaWritable: false), volume(name: "Other"), volume(path: "/Volumes/Other")] {
                try expect(Fake([v]))
            }
        }
        test("read-only status check never remounts") {
            let s = Fake([apple])
            try expect(s, allow: false)
            try check(s.probes == 0, "Read-only status check polled the driver")
        }
        test("protect driver fallback, unsupported filesystems and detached media") {
            for v in [protected, detached, volume(driver: "exfat"), volume(driver: "apfs", writable: true)] {
                try expect(Fake([v]))
            }
        }
        test("extension unavailable") {
            let s = Fake([apple])
            s.readyAfter = 99
            try expect(s)
            try check((1...5).contains(s.probes), "Unexpected readiness attempts")
        }
        test("image active before or during driver wait") {
            for attempt in [1, 2] {
                let s = Fake([apple])
                s.imageAtCheck = attempt
                try expect(s)
                try check(s.imageChecks == attempt, "Image guard not reached")
            }
        }
        test("revalidate before unmount") {
            for v in [volume(uuid: otherID), volume(device: "disk78s3"), protected] {
                try expect(Fake([apple, v]))
            }
        }
        test("another process restored write access while waiting") {
            try expect(Fake([apple, writable]), [.verify], success: true)
        }
        test("busy partition gets at most three normal attempts") {
            let s = Fake([apple, apple, apple, apple])
            s.busyAttempts = 99
            try expect(s, [.unmount, .unmount, .unmount])
        }
        test("retry a transient busy error") {
            let s = Fake([apple, apple, apple, detached, writable])
            s.busyAttempts = 1
            try expect(s, [.unmount, .unmount, .mount, .verify], success: true)
        }
        test("reject reused device after unmount") {
            try expect(Fake([apple, apple, volume(uuid: otherID, path: "", driver: "")]), [.unmount])
        }
        test("occupied mount point is left untouched") {
            let s = Fake([apple, apple, detached])
            s.blocked = true
            try expect(s, [.unmount])
            try check(s.checkedPaths == [sample.path], "Wrong mount point")
        }
        test("system mounted the device independently") {
            try expect(Fake([apple, apple, writable]), [.unmount, .verify], success: true)
        }
        test("failed mount retry is bounded and rechecks the device") {
            let s = Fake([apple, apple, detached, detached])
            s.failedMounts = 99
            try expect(s, [.unmount, .mount, .mount])
            let other = volume(uuid: otherID, driver: "ntfstool", writable: true)
            try expect(Fake([apple, apple, detached, other]), [.unmount, .mount])
        }
        test("one additional native read-only round can succeed") {
            let s = Fake([apple, apple, detached, apple, apple, detached, writable])
            try expect(s, [.unmount, .mount, .unmount, .mount, .verify], success: true)
        }
        test("persistent native read-only cannot loop") {
            let s = Fake([apple, apple, detached, apple, apple, detached, apple])
            try expect(s, [.unmount, .mount, .unmount, .mount])
        }
        test("driver fallback after remount is never retried") {
            try expect(Fake([apple, apple, detached, protected]), [.unmount, .mount])
        }
        test("failed write verification never reports success") {
            let s = Fake([apple, apple, detached, writable])
            s.failWrite = true
            try expect(s, [.unmount, .mount, .verify])
        }
        print("\(total - failed)/\(total) offline tests passed")
        if failed > 0 { exit(1) }
    }
}
