AppSync • Native SwiftUI source • iPhone iOS 16+
Uncompiled and unsigned. Requires a Mac with Xcode to run this project locally.
Open AppSync.xcodeproj. Under AppSync > Signing & Capabilities select your Apple Account Personal Team and change the bundle ID if unavailable. Connect your iPhone, enable Developer Mode if prompted, select the phone and press Run.
For a simulator build on macOS run
xcodebuild -project AppSync.xcodeproj -scheme AppSync -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

Pairing v4 • iOS 16+
On a fresh session, enter the admin email. Check one or more categories and approve once. Changing email or categories clears approval. Request pairing without selecting any files. Compare the six-digit code in the trusted DeviceLink dashboard before approving.
Only after approval, choose individual items within the approved categories. Review the recipient and list before tapping Start sharing. Leaving the app pauses sharing. Remember pairing stores the connection in Keychain, never selected items. To test the first screen with a saved pairing, disconnect and forget first.
Test with dummy files and a test account. Verify unselected categories are unavailable, no items appear before starting, and pause and disconnect work. Check server revocation if offline. The dashboard may keep previously saved copies.
