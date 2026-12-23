AppSync • Native SwiftUI source • iPhone iOS 16+
Uncompiled and unsigned. Requires a Mac with Xcode to run this project locally.
Open AppSync.xcodeproj. Under AppSync > Signing & Capabilities select your Apple Account Personal Team and change the bundle ID if unavailable. Connect your iPhone, enable Developer Mode if prompted, select the phone and press Run.
For a simulator build on macOS run
xcodebuild -project AppSync.xcodeproj -scheme AppSync -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

Test with a harmless local file first. For photos, use Photos > Share > Save to Files. Choose from Files, enter your DeviceLink email and request pairing. Compare the code on the dashboard on a second device before approval. Start sharing and check the file from the dashboard. Pause and end the session. If the app is force-closed, revoke the connection on DeviceLink.
Only selected media are exposed. No address book, call logs, background sync or thumbnail support. Requires a working DeviceLink API at https://api.websketcherss.com. No server credentials included. Live compatibility unverified.
