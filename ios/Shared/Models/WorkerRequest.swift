import Foundation

enum WorkerRequest {
    static func make(_ base: String, _ token: String, path: String, query: [URLQueryItem] = []) throws -> URLRequest {
        guard var components = URLComponents(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil, components.query == nil
        else { throw URLError(.badURL) }
        while components.path.hasSuffix("/") { components.path.removeLast() }
        components.path += "/api/" + path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.setValue("CrackedOura-iOS/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }
}
