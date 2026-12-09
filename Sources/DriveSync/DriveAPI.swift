import Foundation
import UniformTypeIdentifiers

let folderMimeType = "application/vnd.google-apps.folder"

struct DriveFile: Decodable {
    let id: String
    let name: String
    let mimeType: String
    let modifiedTime: String?
    let md5Checksum: String?
    let parents: [String]?
    let exportLinks: [String: String]?

    var isGoogleType: Bool { mimeType.hasPrefix("application/vnd.google-apps.") }
}

private struct FileList: Decodable {
    let nextPageToken: String?
    let files: [DriveFile]
}

enum DriveError: LocalizedError {
    case http(Int, String)
    case missingUploadLocation

    var errorDescription: String? {
        switch self {
        case .http(let code, let message): return "Drive-API \(code): \(message)"
        case .missingUploadLocation: return "Drive hat keine Upload-Adresse geliefert."
        }
    }
}

final class DriveAPI {
    private static let base = "https://www.googleapis.com/drive/v3/files"
    private static let uploadBase = "https://www.googleapis.com/upload/drive/v3/files"
    private static let fileFields = "id,name,mimeType,modifiedTime,md5Checksum,parents,exportLinks"

    private let auth: OAuth
    private let session: URLSession

    init(auth: OAuth) {
        self.auth = auth
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 3600
        session = URLSession(configuration: configuration)
    }

    // MARK: - Read

    func file(_ id: String) async throws -> DriveFile {
        let url = Self.url("\(Self.base)/\(id)", ["fields": Self.fileFields])
        return try decode(try await send(URLRequest(url: url)))
    }

    func children(of folderId: String, foldersOnly: Bool = false) async throws -> [DriveFile] {
        var query = "'\(folderId)' in parents and trashed = false"
        if foldersOnly { query += " and mimeType = '\(folderMimeType)'" }
        var result: [DriveFile] = []
        var pageToken: String?
        repeat {
            var params = ["q": query, "fields": "nextPageToken,files(\(Self.fileFields))", "pageSize": "1000",
                          "includeItemsFromAllDrives": "true"]
            if let pageToken { params["pageToken"] = pageToken }
            let page: FileList = try decode(try await send(URLRequest(url: Self.url(Self.base, params))))
            result += page.files
            pageToken = page.nextPageToken
        } while pageToken != nil
        return result
    }

    func mediaURL(for id: String) -> URL {
        Self.url("\(Self.base)/\(id)", ["alt": "media"])
    }

    func exportURL(for id: String, mimeType: String) -> URL {
        Self.url("\(Self.base)/\(id)/export", ["mimeType": mimeType])
    }

    /// Downloads to a temporary file the caller must move or delete.
    func download(_ url: URL) async throws -> URL {
        try await withRetry {
            let (tmp, response) = try await self.session.download(for: try await self.authorized(URLRequest(url: url)))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                let body = (try? Data(contentsOf: tmp)) ?? Data()
                try? FileManager.default.removeItem(at: tmp)
                throw DriveError.http(status, Self.message(from: body))
            }
            return tmp
        }
    }

    // MARK: - Write

    func createFolder(name: String, parentId: String) async throws -> DriveFile {
        try await sendJSON("POST", Self.base, ["name": name, "mimeType": folderMimeType, "parents": [parentId]])
    }

    /// Renames and/or moves a file or folder.
    func update(_ id: String, name: String?, addParent: String?, removeParent: String?) async throws -> DriveFile {
        var params: [String: String] = [:]
        if let addParent { params["addParents"] = addParent }
        if let removeParent { params["removeParents"] = removeParent }
        var body: [String: Any] = [:]
        if let name { body["name"] = name }
        return try await sendJSON("PATCH", "\(Self.base)/\(id)", body, params)
    }

    func trash(_ id: String) async throws {
        let _: DriveFile = try await sendJSON("PATCH", "\(Self.base)/\(id)", ["trashed": true])
    }

    /// Uploads a new file (`existingId == nil`) or new content for an existing one.
    /// New content for a Google Doc/Sheet/Slides is converted back into that Google file.
    func upload(fileAt localURL: URL, name: String?, parentId: String?, existingId: String?) async throws -> DriveFile {
        let mime = UTType(filenameExtension: localURL.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        var metadata: [String: Any] = [:]
        if let name { metadata["name"] = name }
        if let parentId { metadata["parents"] = [parentId] }

        return try await withRetry {
            // 1. Open a resumable upload session.
            let target = existingId.map { "\(Self.uploadBase)/\($0)" } ?? Self.uploadBase
            var start = URLRequest(url: Self.url(target, ["uploadType": "resumable", "fields": Self.fileFields]))
            start.httpMethod = existingId == nil ? "POST" : "PATCH"
            start.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
            start.setValue(mime, forHTTPHeaderField: "X-Upload-Content-Type")
            start.httpBody = try JSONSerialization.data(withJSONObject: metadata)
            let (startData, startResponse) = try await self.session.data(for: try await self.authorized(start))
            try Self.check(startResponse, startData)
            guard let location = (startResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"),
                  let sessionURL = URL(string: location) else { throw DriveError.missingUploadLocation }

            // 2. Send the whole file in one request.
            var put = URLRequest(url: sessionURL)
            put.httpMethod = "PUT"
            put.setValue(mime, forHTTPHeaderField: "Content-Type")
            let (data, response) = try await self.session.upload(for: put, fromFile: localURL)
            try Self.check(response, data)
            return try self.decode(data)
        }
    }

    // MARK: - Plumbing

    private func sendJSON(_ method: String, _ base: String, _ body: [String: Any],
                          _ params: [String: String] = [:]) async throws -> DriveFile {
        var params = params
        params["fields"] = Self.fileFields
        var request = URLRequest(url: Self.url(base, params))
        request.httpMethod = method
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try decode(try await send(request))
    }

    private func send(_ request: URLRequest) async throws -> Data {
        try await withRetry {
            let (data, response) = try await self.session.data(for: try await self.authorized(request))
            try Self.check(response, data)
            return data
        }
    }

    private func authorized(_ request: URLRequest) async throws -> URLRequest {
        var request = request
        request.setValue("Bearer \(try await auth.validAccessToken())", forHTTPHeaderField: "Authorization")
        return request
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        try JSONDecoder().decode(T.self, from: data)
    }

    private static func url(_ base: String, _ params: [String: String]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "supportsAllDrives", value: "true")]
        return c.url!
    }

    private static func check(_ response: URLResponse, _ data: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw DriveError.http(status, message(from: data)) }
    }

    /// Retries rate limits (403/429) and server errors with exponential backoff.
    private func withRetry<T>(_ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch DriveError.http(let status, let message)
                where attempt < 4 && (status == 429 || status >= 500 || (status == 403 && message.contains("ate limit"))) {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(pow(2.0, Double(attempt))) * 1_000_000_000)
            }
        }
    }

    private static func message(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        return String(data: data.prefix(300), encoding: .utf8) ?? ""
    }
}
