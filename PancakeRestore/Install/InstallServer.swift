import Foundation
import Network
import UIKit

@MainActor
final class InstallServer: ObservableObject {
    static let shared = InstallServer()

    static let defaultManifestService = "https://api.palera.in/genPlist"

    @Published var manifestService = UserDefaults.standard.string(forKey: "manifestService") ?? InstallServer.defaultManifestService {
        didSet { UserDefaults.standard.set(manifestService, forKey: "manifestService") }
    }

    @Published private(set) var serving: URL?
    @Published private(set) var bytesSent: Int64 = 0
    private var listener: NWListener?
    private var background: UIBackgroundTaskIdentifier = .invalid
    private var session: InstallSession?
    private var connections: [NWConnection] = []
    private var publisher: Task<Void, Never>?
    private var idleStop: Task<Void, Never>?

    func install(ipa: URL, bundleID: String, version: String, title: String, record: InstallRecord) async throws {
        closeServer()

        let session = InstallSession(record)
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.handle(connection, file: ipa, session: session) }
        }

        self.listener = listener
        let ready = await Self.start(listener)
        guard self.listener === listener else { return }

        guard ready, let port = listener.port?.rawValue else {
            stop()
            throw CoreError(kind: "install", message: "Could not start the local install server.")
        }

        self.session = session
        serving = ipa
        bytesSent = 0
        publisher = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let total = session.counter.total
                if total != self.bytesSent { self.bytesSent = total }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
        stopWhenIdle(after: 120, reason: "iOS didn't start the install")

        background = UIApplication.shared.beginBackgroundTask(withName: "PancakeRestore install") { [weak self] in
            Task { @MainActor in self?.stop() }
        }

        var manifest = URLComponents(string: manifestService)
        manifest?.queryItems = [
            URLQueryItem(name: "bundleid", value: bundleID),
            URLQueryItem(name: "name", value: title),
            URLQueryItem(name: "version", value: version),
            URLQueryItem(name: "fetchurl", value: "http://127.0.0.1:\(port)/app.ipa"),
        ]
        guard let manifestURL = manifest?.url?.absoluteString,
              let encoded = manifestURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
              let link = URL(string: "itms-services://?action=download-manifest&url=\(encoded)") else {
            stop()
            throw CoreError(kind: "install", message: "The manifest service address is not a valid URL.")
        }

        ConsoleLog.shared.add("Install: serving \(ipa.lastPathComponent) on 127.0.0.1:\(port)")
        ConsoleLog.shared.add("Install: asking iOS to install \(bundleID) \(version) (manifest from \(manifest?.host ?? "?"))")
        UIApplication.shared.open(link) { opened in
            if !opened {
                ConsoleLog.shared.add(.error, "Install: iOS refused to open the itms-services link")
            }
        }
    }

    nonisolated private static func start(_ listener: NWListener) async -> Bool {
        let queue = DispatchQueue(label: "pancakerestore.install", qos: .userInitiated)
        return await withCheckedContinuation { continuation in
            let waiter = ReadyWaiter(continuation)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: waiter.finish(true)
                case .failed, .cancelled: waiter.finish(false)
                default: break
                }
            }
            listener.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) { waiter.finish(false) }
        }
    }

    func stop() {
        closeServer()
        connections.forEach { $0.cancel() }
        connections = []
    }

    private func closeServer() {
        publisher?.cancel()
        publisher = nil
        idleStop?.cancel()
        idleStop = nil
        if serving != nil {
            bytesSent = session?.counter.total ?? bytesSent
            ConsoleLog.shared.add("Install: server stopped after sending \(ByteCountFormatter.string(fromByteCount: bytesSent, countStyle: .file))")
        }
        listener?.cancel()
        listener = nil
        serving = nil
        session = nil
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
    }

    private func stopWhenIdle(after seconds: Int, reason: String) {
        idleStop?.cancel()
        idleStop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, self.serving != nil, self.session?.transfers == 0 else { return }
            ConsoleLog.shared.add("Install: \(reason); stopping the server")
            self.stop()
        }
    }

    private func transferStarted(_ session: InstallSession) {
        session.transfers += 1
        guard session === self.session else { return }
        idleStop?.cancel()
        idleStop = nil
    }

    private func transferEnded(_ session: InstallSession, _ connection: NWConnection, complete: Bool) {
        session.transfers = max(0, session.transfers - 1)
        connections.removeAll { $0 === connection }
        if complete { InstallLog.shared.add(session.record) }
        guard session === self.session else { return }
        if complete {
            stopWhenIdle(after: 5, reason: "iOS has the whole IPA")
        } else {
            stopWhenIdle(after: 60, reason: "iOS didn't come back for the IPA")
        }
    }

    private func handle(_ connection: NWConnection, file: URL, session: InstallSession) {
        guard session === self.session else {
            connection.cancel()
            return
        }
        ConsoleLog.shared.add("Install: iOS installer connected")
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, _ in
            let request = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let line = request.split(separator: "\r\n").first.map(String.init) ?? ""
            let parts = line.split(separator: " ")
            guard parts.count >= 2, parts[1] == "/app.ipa", parts[0] == "GET" || parts[0] == "HEAD" else {
                Self.send(connection, status: "404 Not Found", headers: ["Content-Length": "0"], then: { connection.cancel() })
                return
            }

            guard let handle = try? FileHandle(forReadingFrom: file),
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                Self.send(connection, status: "500 Internal Server Error", headers: ["Content-Length": "0"], then: { connection.cancel() })
                return
            }

            let headers = [
                "Content-Type": "application/octet-stream",
                "Content-Length": String(size),
                "Connection": "close",
            ]
            Self.send(connection, status: "200 OK", headers: headers) {
                if parts[0] == "HEAD" {
                    try? handle.close()
                    connection.cancel()
                } else {
                    Task { @MainActor in
                        self?.connections.append(connection)
                        self?.transferStarted(session)
                    }
                    Self.stream(handle, to: connection, counter: session.counter) { complete in
                        Task { @MainActor in self?.transferEnded(session, connection, complete: complete) }
                    }
                }
            }
        }
    }

    nonisolated private static func send(_ connection: NWConnection, status: String, headers: [String: String], then: @escaping @Sendable () -> Void) {
        var head = "HTTP/1.1 \(status)\r\n"
        for (key, value) in headers { head += "\(key): \(value)\r\n" }
        head += "\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in then() })
    }

    nonisolated private static func stream(_ handle: FileHandle, to connection: NWConnection, counter: ByteCounter, finished: @escaping @Sendable (Bool) -> Void) {
        let chunk = (try? handle.read(upToCount: 1 << 20)) ?? nil
        guard let chunk, !chunk.isEmpty else {
            try? handle.close()
            Task { @MainActor in ConsoleLog.shared.add("Install: finished sending the IPA; iOS is installing it") }
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
                finished(true)
            })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { error in
            if let error {
                try? handle.close()
                connection.cancel()
                Task { @MainActor in ConsoleLog.shared.add(.error, "Install: connection closed early: \(error)") }
                finished(false)
                return
            }
            counter.add(Int64(chunk.count))
            stream(handle, to: connection, counter: counter, finished: finished)
        })
    }
}

private final class InstallSession: @unchecked Sendable {
    let record: InstallRecord
    let counter = ByteCounter()
    var transfers = 0

    init(_ record: InstallRecord) {
        self.record = record
    }
}

private final class ReadyWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func finish(_ ready: Bool) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: ready)
    }
}

final class ByteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0

    var total: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func add(_ bytes: Int64) {
        lock.lock()
        value += bytes
        lock.unlock()
    }
}
