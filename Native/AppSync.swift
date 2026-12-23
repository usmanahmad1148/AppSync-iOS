import UserNotifications
import CoreTransferable
import Contacts
import PhotosUI
import ContactsUI
import QuickLook
import QuickLookThumbnailing
import Security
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
    @Published var message = "Enter the admin email and choose categories."
    @Published var code = ""
    @Published var phase = "select"
    private var token = "", receipt = "", path = ""
    private var job: Task<Void,Never>?
    private var generation = UUID()
    private let client = URLSession(configuration: .ephemeral)
    enum Failure: Error { case invalid }
    @Published var email = ""
    @Published var remember = false
    @Published var history = UserDefaults.standard.stringArray(forKey:"events") ?? []
    @Published var importing = false
    @Published var contacts = [Chosen]()
    @Published private(set) var savedScopes = [String]()
    @Published private(set) var requested = Set<String>()
    @Published var consent = false
    var admin:String { email.trimmingCharacters(in:.whitespacesAndNewlines) }
    var canPair:Bool {
        phase == "select" && consent && !requested.isEmpty &&
        admin.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#,options:.regularExpression) != nil
    }
    func toggleCategory(_ key:String) {
        guard phase == "select" else { return }
        consent = false
        if requested.contains(key) { requested.remove(key) } else { requested.insert(key) }
    }
    var scopes: [String] { Array(Set(files.map(\.scope) + (contacts.isEmpty ? [] : ["contacts"]))) }
    var count: Int { files.count + contacts.count }
    var editable: Bool { phase == "ready" }
    var permitted: Bool { Set(scopes).isSubset(of:Set(savedScopes)) }
    @Published var keepHistory = UserDefaults.standard.object(forKey:"keepHistory") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepHistory,forKey:"keepHistory") }
    }
    func log(_ event:String) {
        guard keepHistory else { return }
        history = Array((["\(Date().formatted()) · "+event]+history).prefix(60))
        UserDefaults.standard.set(history,forKey:"events")
    }
    func clearHistory() { history = []; UserDefaults.standard.removeObject(forKey:"events") }
    init() {
        try? FileManager.default.removeItem(at:staging)
        if let saved = Vault.load() {
            token = saved.key; email = saved.email; savedScopes = saved.scopes
            remember = true; phase = "ready"; message = "Saved pairing. Sharing is off. Select items again."
        }
    }
    func remove(_ f:Media) {
        guard editable else { return }
        files.removeAll { $0.id == f.id }
        if local(f.url) { try? FileManager.default.removeItem(at:f.url) }
    }
    func select(_ urls: [URL]) {
        guard editable else { return }
        for url in urls {
            let access = url.startAccessingSecurityScopedResource(); guard access || local(url) else { continue }
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey,.contentTypeKey]),
                  let type = v.contentType, let mime = type.preferredMIMEType,
                  let size = v.fileSize, size > 0 else { continue }
            let scope = type.conforms(to: .image) ? "photos" : type.conforms(to: .movie) ? "videos" : type.conforms(to: .audio) ? "audio" : ""
            if savedScopes.contains(scope) { files.append(Media(id: scope + "_"+String(Int.random(in:1...9007199254740991)),url:url,scope:scope,mime:mime,size:size)) }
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
    func pair() {
        guard canPair else { return }
        let email = admin
        savedScopes = requested.sorted()
        phase = "pending"
        message = "Requesting approval…"
        let current = generation
        job = Task {
            do {
                let r = try await api("pairing-requests","","POST",["owner_email":email,"device_id":UUID().uuidString.lowercased(),"name":"iPhone","consent":true,"scopes":savedScopes])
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
                    log("Paired")
                    if remember && !Vault.save(Saved(key:key,email:email,scopes:savedScopes)) {
                        remember = false; message = "Paired for this session only. Keychain unavailable."
                    }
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
        guard phase == "sharing", scopes.contains(scope), savedScopes.contains(scope) else { throw Failure.invalid }
        let base = "device/requests/"+id+"/"
        if scope == "contacts", c["action"] as? String == "list" {
            let q = p["query"] as? String ?? ""
            let rows: [JSON] = contacts.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) || $0.number.contains(q) }.map { ["id":$0.id,"name":$0.name,"phones":[$0.number]] }
            try await api(base+"complete",token,"POST",["items":rows])
            log("Returned \(rows.count) selected contact entries")
            return
        }
        let allowed = files.filter { $0.scope == scope }
        guard !allowed.isEmpty else { throw Failure.invalid }
        if c["action"] as? String == "list" {
            let query = p["query"] as? String ?? ""
            let before = Int(p["cursor"] as? String ?? "") ?? Int.max
            let matches = allowed.sorted { indexOf($0) > indexOf($1) }.filter { f in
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
              let f = allowed.first(where: { $0.id == fileID }) else { throw Failure.invalid }
        let access = f.url.startAccessingSecurityScopedResource()
        guard access || local(f.url) else { throw Failure.invalid }
        defer { if access { f.url.stopAccessingSecurityScopedResource() } }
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
        log("Sent \(length) bytes of \(scope)")
    }
    func start() {
        guard phase == "ready", count > 0, permitted, !importing else { return }
        log("Started sharing \(count) items")
        phase = "sharing"
        message = "DeviceLink can view and save the listed items."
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
    func pause(notify:Bool = false) {
        guard phase == "sharing" else { return }
        generation = UUID()
        job?.cancel()
        phase = "ready"
        message = "Sharing paused."
        log("Paused")
        if notify && UserDefaults.standard.bool(forKey:"pauseAlerts") {
            let content = UNMutableNotificationContent()
            content.title = "AppSync paused"
            content.body = "Sharing stopped when you left the app."
            let request = UNNotificationRequest(identifier:"pause",content:content,trigger:UNTimeIntervalNotificationTrigger(timeInterval:1,repeats:false))
            UNUserNotificationCenter.current().add(request,withCompletionHandler:nil)
        }
    }
    func end() {
        generation = UUID()
        job?.cancel()
        phase = "closing"
        requested.removeAll(); savedScopes = []; consent = false
        Vault.clear(); contacts = []; log("Ended session")
        try? FileManager.default.removeItem(at:staging)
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

struct Chosen: Identifiable {
    let id = "contact_"+String(Int.random(in:1...9007199254740991))
    let name: String
    let number: String
}
func indexOf(_ f:Media) -> Int { Int(f.id.split(separator:"_").last ?? "0") ?? 0 }
let staging = FileManager.default.temporaryDirectory.appendingPathComponent("AppSyncMedia",isDirectory:true)
func local(_ url:URL) -> Bool { url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == staging.standardizedFileURL.path }
struct Saved: Codable { let key:String; let email:String; let scopes:[String] }
enum Vault {
    static var query:[String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.websketcherss.appsync",kSecAttrAccount as String:"DeviceLink"] }
    static func clear() { SecItemDelete(query as CFDictionary) }
    static func save(_ item:Saved) -> Bool {
        guard let data = try? JSONEncoder().encode(item) else { return false }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        clear()
        return SecItemAdd(q as CFDictionary,nil) == errSecSuccess
    }
    static func load() -> Saved? {
        var q = query
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result) == errSecSuccess,let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Saved.self,from:data)
    }
}
struct PickedMedia: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType:.image) { try copy($0.file) }
        FileRepresentation(importedContentType:.movie) { try copy($0.file) }
    }
    static func copy(_ source:URL) throws -> PickedMedia {
        let folder = staging.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let url = folder.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at:source,to:url)
        return PickedMedia(url:url)
    }
}
struct ContactChooser: UIViewControllerRepresentable {
    let done:(Chosen?)->Void
    class Delegate:NSObject,CNContactPickerDelegate {
        let done:(Chosen?)->Void
        init(_ done:@escaping (Chosen?)->Void) { self.done = done }
        func contactPickerDidCancel(_ picker:CNContactPickerViewController) { done(nil) }
        func contactPicker(_ picker:CNContactPickerViewController,didSelect contactProperty:CNContactProperty) {
            guard let phone = contactProperty.value as? CNPhoneNumber else { done(nil); return }
            let c = contactProperty.contact
            let name = [c.isKeyAvailable(CNContactGivenNameKey) ? c.givenName : "",c.isKeyAvailable(CNContactFamilyNameKey) ? c.familyName : ""].joined(separator:" ").trimmingCharacters(in:.whitespaces)
            done(Chosen(name:name.isEmpty ? "Contact" : name,number:phone.stringValue))
        }
    }
    func makeCoordinator() -> Delegate { Delegate(done) }
    func makeUIViewController(context:Context) -> CNContactPickerViewController {
        let picker = CNContactPickerViewController()
        picker.delegate = context.coordinator
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey]
        picker.predicateForEnablingContact = NSPredicate(format:"phoneNumbers.@count > 0")
        picker.predicateForSelectionOfContact = NSPredicate(value:false)
        picker.predicateForSelectionOfProperty = NSPredicate(format:"key == %@",CNContactPhoneNumbersKey)
        return picker
    }
    func updateUIViewController(_ controller:CNContactPickerViewController,context:Context) {}
}
struct Thumbnail:View {
    let url:URL
    @State private var image:UIImage?
    var body:some View {
        Group {
            if let image { Image(uiImage:image).resizable().scaledToFill() }
            else { Image(systemName:"doc").foregroundColor(.teal) }
        }.frame(width:48,height:48).clipShape(RoundedRectangle(cornerRadius:9)).task(id:url) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let req = QLThumbnailGenerator.Request(fileAt:url,size:CGSize(width:48,height:48),scale:3,representationTypes:.all)
            if let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for:req) { image = result.uiImage }
        }
    }
}
struct Home:View {
    @StateObject private var s = Session()
    @Environment(\.scenePhase) private var scene
    @State private var photos = [PhotosPickerItem]()
    @State private var files = false
    @State private var contact = false
    
    @State private var preview:URL?
    @State private var scoped:URL?
    @State private var health = ""
    @State private var showPhotos = false
    @State private var photoKind = "photos"
    @State private var alertStatus:UNAuthorizationStatus = .notDetermined
    @State private var alertError = ""
    @AppStorage("pauseAlerts") private var pauseAlerts = false
    @Environment(\.openURL) private var openURL
    var body:some View {
        TabView {
            NavigationStack {
                Form {
                    if s.phase != "select" {
                    Section {
                        Label(s.phase == "sharing" ? "Sharing now" : "Sharing off",systemImage:s.phase == "sharing" ? "antenna.radiowaves.left.and.right" : "lock.fill").font(.headline)
                        Text(s.message)
                        if !s.code.isEmpty { Text(s.code).font(.largeTitle.monospacedDigit().bold()) }
                    }
                    }
                    server
                    if s.phase == "select" {
                        pairingCategories
                    } else if s.phase == "ready" || s.phase == "sharing" {
                        accessControls
                        selection
                    }
                    approval
                }.navigationTitle("AppSync").scrollDismissesKeyboard(.interactively)
            }.tabItem { Label("Dashboard",systemImage:"square.grid.2x2") }
            NavigationStack {
                Form {
                    Section("Device permissions") {
                        Text("Choose categories on the dashboard, then pair. Use the switches after approval to select individual items.")
                        ForEach(["photos","videos","audio","contacts"],id:\.self) { key in
                            LabeledContent(key.capitalized,value:selected(key) == 0 ? (s.requested.contains(key) || s.savedScopes.contains(key) ? "Selected category" : "Off") : "\(selected(key)) chosen")
                        }
                    }
                    Section("Pause notifications") {
                        Text(alertDescription)
                        if alertStatus == .notDetermined {
                            Button("Enable pause notifications") {
                                Task {
                                    do {
                                        pauseAlerts = try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert])
                                        await checkAlerts()
                                    } catch { alertError = "Could not request notifications. Check iPhone Settings." }
                                }
                            }
                        } else if alertStatus != .denied {
                            Toggle("Notify when sharing pauses",isOn:$pauseAlerts)
                        }
                        if !alertError.isEmpty { Text(alertError) }
                        Text("Optional. Receive an alert when leaving the app pauses a sharing session.").font(.caption)
                    }
                    Section("Privacy") {
                        Toggle("Save activity history",isOn:$s.keepHistory)
                        Button("Clear saved history",role:.destructive) { s.clearHistory() }
                        Button("Open iPhone Settings") {
                            if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        if s.phase == "sharing" { Button("Pause all sharing") { s.pause() } }
                        if s.phase == "sharing" || s.phase == "ready" {
                            Button("Disconnect and forget",role:.destructive) { s.end() }.disabled(s.importing)
                        }
                    }
                }.navigationTitle("Permissions")
            }.tabItem { Label("Permissions",systemImage:"hand.raised") }
            NavigationStack {
                List {
                    if !s.keepHistory { Text("History recording is off.") }
                    if s.history.isEmpty { Text("No activity yet") }
                    ForEach(s.history.indices,id:\.self) { i in Text(s.history[i]) }
                }.navigationTitle("Activity").toolbar { Button("Clear") { s.clearHistory() } }
            }.tabItem { Label("History",systemImage:"clock") }
        }.tint(.teal)
        .task { await checkAlerts() }
        .onChange(of:scene) { value in
            if value != .active { s.pause(notify:true) }
            else {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers:["pause"])
                Task { await checkAlerts() }
            }
        }
        .photosPicker(isPresented:$showPhotos,selection:$photos,maxSelectionCount:30,matching:photoKind == "photos" ? .images : .videos)
        .onChange(of:s.email) { _ in if s.phase == "select" { s.consent = false } }
        .fileImporter(isPresented:$files,allowedContentTypes:[.audio],allowsMultipleSelection:true) { result in
            if let urls = try? result.get() { s.select(urls) }
        }
        .sheet(isPresented:$contact) {
            ContactChooser { value in
                contact = false
                if let value, s.editable, s.savedScopes.contains("contacts") { s.contacts.append(value) }
            }
        }
        .quickLookPreview($preview)
        .onChange(of:preview) { value in if value == nil { scoped?.stopAccessingSecurityScopedResource(); scoped = nil } }
        .onChange(of:photos) { items in
            guard !items.isEmpty else { return }
            s.importing = true
            Task { @MainActor in
                var urls = [URL]()
                for item in items {
                    if let file = try? await item.loadTransferable(type:PickedMedia.self) { urls.append(file.url) }
                }
                s.select(urls)
                if urls.count != items.count { s.message = "Some items could not be imported. Check the list." }
                photos = []; s.importing = false
            }
        }
    }
    var server:some View {
        Section("DeviceLink · Pairing v4") {
            Text("api.websketcherss.com").font(.subheadline)
            TextField("Admin email",text:$s.email).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled().disabled(s.phase != "select")
            Button("Test connection") {
                Task {
                    health = "Checking…"
                    do {
                        let (_,r) = try await URLSession.shared.data(from:URL(string:"https://api.websketcherss.com/up")!)
                        health = (r as? HTTPURLResponse)?.statusCode == 200 ? "Server reachable" : "Check server"
                    } catch { health = "Connection failed" }
                }
            }
            if !health.isEmpty { Text(health).font(.caption) }
            if s.phase == "select" { Toggle("Remember pairing in Keychain",isOn:$s.remember) }
        }
    }
    func checkAlerts() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        alertStatus = settings.authorizationStatus
        if alertStatus == .denied { pauseAlerts = false }
    }
    var alertDescription:String {
        switch alertStatus {
        case .authorized: return "Allowed by iOS"
        case .denied: return "Denied. Change access in iPhone Settings."
        case .notDetermined: return "Not requested"
        default: return "Limited authorization"
        }
    }
    func selected(_ key:String) -> Int {
        key == "contacts" ? s.contacts.count : s.files.filter { $0.scope == key }.count
    }
    func choose(_ key:String) {
        guard s.editable, s.savedScopes.contains(key), !s.importing else { return }
        switch key {
        case "contacts": contact = true
        case "audio": files = true
        default: photoKind = key; showPhotos = true
        }
    }
    func category(_ key:String) -> some View {
        let n = selected(key)
        let enabled = Binding<Bool>(get:{ selected(key) > 0 },set:{ value in
            guard s.editable, s.savedScopes.contains(key), !s.importing else { return }
                if value { choose(key) }
            else if key == "contacts" { s.contacts = [] }
            else { for f in s.files.filter({ $0.scope == key }) { s.remove(f) } }
        })
        return Toggle(isOn:enabled) {
            VStack(alignment:.leading) {
                Text(key.capitalized)
                Text(n == 0 ? "Off" : "\(n) selected · " + (s.phase == "sharing" ? "Sharing" : "Ready")).font(.caption).foregroundColor(.secondary)
            }
        }.disabled(!s.editable || s.importing)
    }
    var accessControls:some View {
        Section {
            ForEach(s.savedScopes,id:\.self) { key in category(key) }
            if s.importing { ProgressView("Importing…") }
            if s.phase == "sharing" { Button("Pause to change permissions") { s.pause() } }
        } header: { Text("Permissions & sharing") } footer: {
            Text("Turn on a category to choose items. Turning it off removes its selection. Review all items before approving.")
        }
    }
    var selection:some View {
        Section("Data access · \(s.count) selected") {
            if s.editable && !s.importing {
                ForEach(["photos","videos","audio"],id:\.self) { key in
                    if selected(key) > 0 { Button("Add more "+key) { choose(key) } }
                }
            }
            ForEach(s.files) { f in
                HStack {
                    Thumbnail(url:f.url)
                    Button(f.url.lastPathComponent) {
                        if f.url.startAccessingSecurityScopedResource() { scoped = f.url }
                        preview = f.url
                    }.buttonStyle(.borderless)
                    Spacer()
                    if s.editable { Button("Remove") { s.remove(f) }.buttonStyle(.borderless) }
                }
            }
            ForEach(s.contacts) { c in
                VStack(alignment:.leading) {
                    Text(c.name); Text(c.number).font(.caption)
                    if s.editable { Button("Remove") { s.contacts = [] } }
                }
            }
        }
    }
    var pairingCategories:some View {
        Section {
            ForEach(["photos","videos","audio","contacts"],id:\.self) { key in
                Button { s.toggleCategory(key) } label: {
                    Label(key.capitalized,systemImage:s.requested.contains(key) ? "checkmark.square.fill" : "square")
                }.accessibilityValue(s.requested.contains(key) ? "Checked" : "Unchecked")
            }
        } header: { Text("Data access") } footer: {
            Text("Choose categories for this pairing. After approval, select the items to share on this iPhone.")
        }
    }
    var approval:some View {
        Section {
            if s.phase == "select" {
                Button { s.consent.toggle() } label: {
                    Label("I approve access to these categories for this server when I start sharing.",systemImage:s.consent ? "checkmark.square.fill" : "square")
                }.disabled(s.requested.isEmpty).accessibilityValue(s.consent ? "Checked" : "Unchecked")
                Button("Request pairing") { s.pair() }.disabled(!s.canPair)
            }
            if s.phase == "ready" {
                Button("Start sharing") { s.start() }.disabled(!s.permitted || s.importing || s.count == 0)
            }
            if s.phase == "sharing" { Button("Pause sharing") { s.pause() } }
            if s.phase != "select" {
                Button(s.phase == "pending" ? "Cancel pairing" : "Disconnect and forget",role:.destructive) { s.end() }.disabled(s.phase == "closing" || s.importing)
            }
        } footer: {
            Text("Pairing sends the owner email, device ID and categories. Only listed items can be viewed and saved by this owner after you start sharing. Leaving AppSync pauses transfers. Disconnecting cannot erase saved copies.")
        }
    }
}
