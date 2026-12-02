import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum StoreIngest {
    static let defaultBaseURL = "http://localhost:3000"
    static let baseURLKey = "storeIngestBaseURL"
    static let enabledKey = "storePublishingEnabled"
    static let autoSyncKey = "storeAutoSync"

    static func shouldPublish(enabled: Bool, autoSync: Bool, storeEnabledBoard: Bool) -> Bool {
        enabled && (autoSync || storeEnabledBoard)
    }

    struct Pin: Encodable, Sendable {
        struct BoardMetadata: Encodable, Sendable {
            let id: UUID
            let name: String
            let storeEnabled: Bool
        }

        struct Image: Encodable, Sendable {
            let fileName: String
            let contentType: String
            let dataBase64: Data
        }

        let pinId: UUID
        let title: String
        let sourceUrl: String?
        let image: Image
        let board: BoardMetadata
    }

    struct Links: Codable, Equatable, Sendable {
        let cheapestSupplierUrl: String
        let storefrontProductUrl: String
    }

    enum Failure: LocalizedError {
        case invalidBaseURL, invalidResponse, invalidLinks, httpStatus(Int)

        var errorDescription: String? {
            switch self {
            case .invalidBaseURL: return "Invalid store base URL"
            case .invalidResponse: return "Invalid store response"
            case .invalidLinks: return "Store response did not contain valid web links"
            case .httpStatus(let status): return "Store returned HTTP \(status)"
            }
        }
    }

    static func webURL(_ value: String) -> URL? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func endpoint(for baseURL: String) -> URL? {
        guard let url = webURL(baseURL), url.query == nil, url.fragment == nil else { return nil }
        return url.appendingPathComponent("api").appendingPathComponent("ingest").appendingPathComponent("pin")
    }

    static func request(for pin: Pin, baseURL: String) throws -> URLRequest {
        guard let url = endpoint(for: baseURL) else { throw Failure.invalidBaseURL }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(pin)
        return request
    }

    static func decodeLinks(_ data: Data, response: URLResponse) throws -> Links {
        guard let response = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(response.statusCode) else { throw Failure.httpStatus(response.statusCode) }
        let links = try JSONDecoder().decode(Links.self, from: data)
        guard webURL(links.cheapestSupplierUrl) != nil,
              webURL(links.storefrontProductUrl) != nil else { throw Failure.invalidLinks }
        return links
    }

    static func publish(_ pin: Pin, baseURL: String) async throws -> Links {
        let request = try request(for: pin, baseURL: baseURL)
        return try await withCheckedThrowingContinuation { continuation in
            session.dataTask(with: request) { data, response, error in
                continuation.resume(with: Result {
                    if let error { throw error }
                    guard let data, let response else { throw Failure.invalidResponse }
                    return try decodeLinks(data, response: response)
                })
            }.resume()
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
