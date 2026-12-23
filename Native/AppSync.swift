import SwiftUI
import UniformTypeIdentifiers

@main struct AppSync: App {
    var body: some Scene { WindowGroup { Home() } }
}

struct Media: Identifiable {
    let id: String, url: URL, scope: String, mime: String, size: Int
}

@MainActor final class Session: ObservableObject {
    typealias JSON = [String:Any]
    @Published var files = [Media]()
    @Published var message = "Select media from Files to begin."
    @Published var code = ""
    @Published var phase = "select"
    private var token = "", receipt = "", path = ""
    private var job: Task<Void,Never>?
    private var generation = UUID()
    private let client = URLSession(configuration: .ephemeral)
    enum Failure: Error { case invalid }
    func select(_ urls: [URL]) {
        guard phase == "select" else { return }
        files.removeAll()
        for url in urls {
            guard url.startAccessingSecurityScopedResource() else { continue }
            defer { url.stopAccessingSecurityScopedResource() }
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey,.contentTypeKey]),
                  let type = v.contentType, let mime = type.preferredMIMEType,
                  let size = v.fileSize, size > 0 else { continue }
            let scope = type.conforms(to: .image) ? "photos" : type.conforms(to: .movie) ? "videos" : type.conforms(to: .audio) ? "audio" : ""
            if !scope.isEmpty { files.append(Media(id: scope + "_"+String(files.count+1),url:url,scope:scope,mime:mime,size:size)) }
        }
        message = "\(files.count) selected. Nothing shared yet."
    }
    @discardableResult func api(_ route: String,_ key: String = "",_ method: String = "GET",_ body: JSON? = nil) async throws -> JSON {
        try Task.checkCancellation()
        guard let url = URL(string:"https://api.websketcherss.com/api/"+route), url.host == "api.websketcherss.com" else { throw Failure.invalid }
        var req = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:30)
        req.httpMethod = method
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        if !key.isEmpty { req.setValue("Bearer "+key,forHTTPHeaderField:"Authorization") }
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject:body)
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        }
        let (data,response) = try await client.data(for:req,delegate:NoRedirect())
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,(200...299).contains(http.statusCode) else { throw Failure.invalid }
        if data.isEmpty { return [:] }
        return try JSONSerialization.jsonObject(with:data) as? JSON ?? [:]
    }
    func pair(_ email:String) {
        phase = "pending"
        message = "Requesting approval…"
        let current = generation
        job = Task {
            do {
                let r = try await api("pairing-requests","","POST",["owner_email":email,"device_id":UUID().uuidString.lowercased(),"name":"iPhone","consent":true,"scopes":Array(Set(files.map(\.scope)))])
                guard let id = r["request_id"] as? String, let poll = r["poll_token"] as? String,
                      let digits = r["verification_code"] as? String, digits.count == 6,
                      let seconds = r["expires_in"] as? Int,(1...600).contains(seconds) else { throw Failure.invalid }
                path = "pairing-requests/"+id
                code = digits
                receipt = poll
                message = "Match this code on DeviceLink before approving."
                let deadline = Date().addingTimeInterval(Double(seconds))
                while Date() < deadline {
                    try await Task.sleep(nanoseconds:2_000_000_000)
                    let status = try await api(path,poll)["status"] as? String
                    if status == "pending" { continue }
                    guard status == "approved" || status == "paired" else { throw Failure.invalid }
                    let claim = try await api(path+"/claim",poll,"POST")
                    guard let key = claim["token"] as? String,!key.isEmpty else { throw Failure.invalid }
                    token = key
                    _ = try? await api(path,poll,"DELETE")
                    try Task.checkCancellation()
                    phase = "ready"
                    code = ""
                    message = "Paired. Sharing is off."
                    return
                }
                throw Failure.invalid
            } catch {
                if generation == current { phase = "failed"; code = ""; message = "Pairing failed or expired. Reset to retry." }
            }
        }
    }
    func serve(_ c:JSON) async throws {
        guard let id = c["id"] as? String,let p = c["parameters"] as? JSON,let scope = p["scope"] as? String else { throw Failure.invalid }
        let base = "device/requests/"+id+"/"
        let allowed = files.filter { $0.scope == scope }
        guard !allowed.isEmpty else { throw Failure.invalid }
        if c["action"] as? String == "list" {
            let query = p["query"] as? String ?? ""
            let before = Int(p["cursor"] as? String ?? "") ?? Int.max
            let matches = allowed.reversed().filter { f in
                let index = Int(f.id.split(separator:"_").last ?? "0") ?? 0
                return index < before && (query.isEmpty || f.url.lastPathComponent.localizedCaseInsensitiveContains(query))
            }
            let page = matches.prefix(max(1,min(100,p["limit"] as? Int ?? 24)))
            let rows: [JSON] = page.map { ["id":$0.id,"name":$0.url.lastPathComponent,"size":$0.size,"mime_type":$0.mime] }
            var payload: JSON = ["items":rows]
            if matches.count > page.count,let suffix = page.last?.id.split(separator:"_").last { payload["next_cursor"] = String(suffix) }
            try await api(base+"complete",token,"POST",payload)
            return
        }
        guard c["action"] as? String == "stream",let fileID = p["file_id"] as? String,
              let f = allowed.first(where: { $0.id == fileID }),f.url.startAccessingSecurityScopedResource() else { throw Failure.invalid }
        defer { f.url.stopAccessingSecurityScopedResource() }
        let handle = try FileHandle(forReadingFrom:f.url)
        defer { try? handle.close() }
        let w = try await api(base+"start",token,"POST",["total_size":f.size,"content_type":f.mime])
        guard let start = w["start"] as? Int,let length = w["length"] as? Int,let n = w["chunk_bytes"] as? Int,
              (0...f.size).contains(start),(0...(f.size-start)).contains(length),(1...262144).contains(n) else { throw Failure.invalid }
        try handle.seek(toOffset:UInt64(start))
        var left = length, seq = 0
        while left > 0 {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount:min(left,n)),!data.isEmpty else { throw Failure.invalid }
            try await api(base+"chunks",token,"POST",["sequence":seq,"data":data.base64EncodedString()])
            left -= data.count
            seq += 1
        }
    }
    func start() {
        phase = "sharing"
        message = "DeviceLink can view and save the listed files."
        let current = generation
        job = Task {
            do {
                while !Task.isCancelled {
                    let r = try await api("device/commands/poll",token)
                    guard let commands = r["commands"] as? [JSON] else { throw Failure.invalid }
                    for c in commands { try await serve(c) }
                    try await Task.sleep(nanoseconds:1_200_000_000)
                }
            } catch { if generation == current { pause(); message = "Transfer interrupted. Sharing paused." } }
        }
    }
    func pause() {
        guard phase == "sharing" else { return }
        generation = UUID()
        job?.cancel()
        phase = "ready"
        message = "Sharing paused."
    }
    func end() {
        generation = UUID()
        job?.cancel()
        phase = "closing"
        code = ""
        Task {
            do {
                if !token.isEmpty { try await api("device/connection",token,"DELETE") }
                else if !path.isEmpty { try await api(path+"/cancel",receipt,"POST") }
                message = "Session closed."
            } catch { message = "Stopped locally. Check DeviceLink and revoke any remaining connection." }
            token = ""; receipt = ""; path = ""; files = []; phase = "select"
        }
    }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

struct Home: View {
    @StateObject private var s = Session()
    @Environment(\.scenePhase) private var scene
    @State private var email = ""
    @State private var picking = false
    var body: some View {
        NavigationStack {
            Form {
                Section("DeviceLink · api.websketcherss.com") {
                    Text(s.message)
                    if !s.code.isEmpty { Text(s.code).font(.largeTitle.monospacedDigit().bold()) }
                    TextField("Dashboard owner email",text:$email).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(s.phase != "select")
                }
                Section("Selected media") {
                    if s.phase == "select" { Button("Choose from Files") { picking = true } }
                    ForEach(s.files) { f in Text(f.url.lastPathComponent) }
                }
                Section {
                    if s.phase == "select" {
                        Button("Request pairing") { s.pair(email) }.disabled(!email.contains("@") || s.files.isEmpty)
                    } else {
                        if s.phase == "ready" { Button("Start sharing selected files") { s.start() } }
                        if s.phase == "sharing" { Button("Pause sharing") { s.pause() } }
                        Button("End session",role:.destructive) { s.end() }.disabled(s.phase == "closing")
                    }
                } footer: { Text("The paired account can save copies while sharing. Leaving the app pauses transfers. End the session before closing.") }
            }.navigationTitle("AppSync").tint(.teal)
        }.fileImporter(isPresented:$picking,allowedContentTypes:[.image,.movie,.audio],allowsMultipleSelection:true) { result in
            if let urls = try? result.get() { s.select(urls) }
        }.onChange(of:scene) { value in if value != .active { s.pause() } }
    }
}
