import Foundation
import Network

/// Tiny loopback-only HTTP endpoint the browser extension posts image links to.
final class SlapServer {
    static let port: UInt16 = 47821
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "binterez.server")

    func start() {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }
                connection.start(queue: self.queue)
                self.read(connection, buffer: Data())
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("Binterez: could not start server: \(error)")
        }
    }

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Request(buffer) {
                self.route(request, connection)
            } else if done || error != nil || buffer.count > 1_000_000 {
                connection.cancel()
            } else {
                self.read(connection, buffer: buffer)
            }
        }
    }

    private func route(_ request: Request, _ connection: NWConnection) {
        // Only browser extensions (or local tools with no Origin) may talk to us — never a web page.
        let origin = request.headers["origin"]
        if let origin, !["moz-extension://", "safari-web-extension://", "chrome-extension://"]
            .contains(where: origin.hasPrefix) {
            return send(connection, status: "403 Forbidden", json: ["ok": false, "error": "forbidden"], origin: nil)
        }

        switch (request.method, request.path) {
        case ("OPTIONS", _):
            send(connection, status: "204 No Content", json: nil, origin: origin)
        case ("GET", "/ping"):
            Task { @MainActor in
                let store = Store.shared
                self.send(connection, status: "200 OK", json: [
                    "ok": true,
                    "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
                    "board": store.current.name,
                    "current": store.currentID.uuidString,
                    "boards": store.boards.map { ["id": $0.id.uuidString, "name": $0.name] },
                ], origin: origin)
            }
        case ("POST", "/slap"):
            guard let body = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let raw = body["url"] as? String, let url = URL(string: raw) else {
                return send(connection, status: "400 Bad Request", json: ["ok": false, "error": "bad request"], origin: origin)
            }
            let page = body["page"] as? String
            let title = body["title"] as? String
            let boardID = (body["board"] as? String).flatMap(UUID.init)
            if body["board"] is String, boardID == nil {
                return send(connection, status: "400 Bad Request", json: ["ok": false, "error": "bad board id"], origin: origin)
            }
            let video = (body["video"] as? String).flatMap(URL.init)
            Task { @MainActor in
                do {
                    let board = try await Importer.slap(url: url, page: page, title: title, board: boardID, video: video)
                    self.send(connection, status: "200 OK", json: ["ok": true, "board": board], origin: origin)
                } catch {
                    self.send(connection, status: "502 Bad Gateway",
                              json: ["ok": false, "error": error.localizedDescription], origin: origin)
                }
            }
        default:
            send(connection, status: "404 Not Found", json: ["ok": false, "error": "not found"], origin: origin)
        }
    }

    private func send(_ connection: NWConnection, status: String, json: [String: Any]?, origin: String?) {
        let body = json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if let origin {
            head += "Access-Control-Allow-Origin: \(origin)\r\nAccess-Control-Allow-Headers: content-type\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
        }
        head += "\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    private struct Request {
        var method: String
        var path: String
        var headers: [String: String] = [:]
        var body: Data

        /// Returns nil until the whole request has arrived.
        init?(_ data: Data) {
            guard let split = data.range(of: Data("\r\n\r\n".utf8)),
                  let head = String(data: data[..<split.lowerBound], encoding: .utf8) else { return nil }
            var lines = head.components(separatedBy: "\r\n")
            let start = lines.removeFirst().split(separator: " ")
            guard start.count >= 2 else { return nil }
            method = String(start[0])
            path = String(start[1].split(separator: "?").first ?? "")
            for line in lines {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            let rest = data[split.upperBound...]
            guard rest.count >= length else { return nil }
            body = Data(rest.prefix(length))
        }
    }
}
