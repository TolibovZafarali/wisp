// macOS only. Build with swiftc -swift-version 6 -parse-as-library -D DEBUG Wisp/Security/*.swift Tools/InterruptionDrill.swift -o build/interruptions
import CryptoKit
import Darwin
import Foundation

private struct Snapshot: VaultState {
    var blobIDs = Set<UUID>()
}

@main
enum InterruptionDrill {
    private enum Stage: String, CaseIterable { case seal, staged, publish, committed }
    private static let first = Data("Fictional subscription receipt".utf8)
    private static let second = Data("Fictional revised receipt".utf8)

    static func main() async {
        do { try await run() }
        catch { print("Drill failed", error); exit(1) }
    }

    private static func run() async throws {
        if CommandLine.arguments.count == 3 {
            guard let id = UUID(uuidString: CommandLine.arguments[1]),
                  let stage = Stage(rawValue: CommandLine.arguments[2]), let key = readLine() else { exit(2) }
            try await interrupt(id: id, stage: stage, key: key)
            exit(3)
        }
        for stage in Stage.allCases { try await verify(stage) }
    }

    private static func root(_ id: UUID) -> URL {
        URL.temporaryDirectory.appendingPathComponent("WispDrill-" + id.uuidString, isDirectory: true)
    }

    private static func terminate() -> Never {
        guard kill(getpid(), SIGKILL) == 0 else { _exit(4) }
        while true { pause() }
    }

    private static func interrupt(id: UUID, stage: Stage, key: String) async throws {
        let vault = Vault<Snapshot>(testDirectory: root(id))
        try await vault.create(initial: Snapshot(), recoveryKey: key)
        let original = try await vault.store(first)
        try await vault.save(Snapshot(blobIDs: [original]))
        let (keys, _) = try await vault.unlocked()
        if stage == .seal {
            let blob = UUID()
            var offset = 0
            _ = try VaultBlob.write(to: vault.files.object(blob), id: blob, secrets: keys,
                                    size: UInt64(VaultBlob.chunk + 1)) { count in
                if offset > 0 { terminate() }
                offset += count
                return Data(repeating: 42, count: count)
            }
        }
        let pending = try await vault.store(second)
        if stage == .staged { _exit(73) }
        if stage == .publish {
            // Simulate process death after a partial write, before the atomic rename.
            try VaultFiles.write(vault.files.catalog, replacing: true) { file in
                try file.write(contentsOf: Data(repeating: 1, count: 512))
                try file.synchronize()
                terminate()
            }
        }
        try await vault.save(Snapshot(blobIDs: [original, pending]))
        terminate()
    }

    private static func verify(_ stage: Stage) async throws {
        let id = UUID()
        let url = root(id)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: url) }
        let key = VaultSecrets.newRecoveryKey()
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = [id.uuidString, stage.rawValue]
        process.standardInput = pipe
        try process.run()
        try pipe.fileHandleForWriting.write(contentsOf: Data((key + "\n").utf8))
        try pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        print(stage.rawValue, "interruption", process.terminationReason.rawValue, process.terminationStatus)
        guard stage == .staged ? (process.terminationReason == .exit && process.terminationStatus == 73)
                : (process.terminationReason == .uncaughtSignal && process.terminationStatus == SIGKILL)
        else { throw VaultError.storage }
        let replacement = Vault<Snapshot>(testDirectory: url)
        let state = try await replacement.recover(key: key)
        var recovered = Set<Data>()
        for blob in state.blobIDs { recovered.insert(try await replacement.read(blob)) }
        let expected: Set<Data> = stage == .committed ? [first, second] : [first]
        guard recovered == expected, state.blobIDs.count == expected.count else { throw VaultError.damaged }
        try await replacement.compact()
        try await replacement.verifyIntegrity()
        let disk = try FileManager.default.contentsOfDirectory(atPath: replacement.files.objects.path)
        guard Set(disk) == Set(state.blobIDs.map(\.uuidString)) else { throw VaultError.damaged }
        await replacement.lock()
        print(stage.rawValue, "recovered", expected.count, "verified objects, no uncommitted objects")
    }
}
