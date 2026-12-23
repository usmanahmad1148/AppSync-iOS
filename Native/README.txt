AppSync • Native SwiftUI source • iPhone iOS 16+
Uncompiled and unsigned. Requires a Mac with Xcode to run this project locally.
Open AppSync.xcodeproj. Under AppSync > Signing & Capabilities select your Apple Account Personal Team and change the bundle ID if unavailable. Connect your iPhone, enable Developer Mode if prompted, select the phone and press Run.
For a simulator build on macOS run
xcodebuild -project AppSync.xcodeproj -scheme AppSync -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build

Version 2 • consent and test checklist
Use a test account and dummy media. Choose individual photos, videos, audio, or one name and number. Review the list. The system pickers remain under iOS control.
Check the single category consent box. Editing the recipient or selection must clear it. Pair with your own DeviceLink account and match the verification code. Confirm nothing is listed remotely until you tap Start sharing.
Test selected files only. Leave the app and verify it pauses. Pause before changing the selection. New categories need a new pairing. Check History and clear it. History stores counts, event types and timestamps, not payloads.
If Remember pairing was on, relaunch and verify sharing is off with an empty list. Disconnect and forget clears local pairing and attempts server revocation. Verify revocation from the dashboard if offline.
Local previews only. No automatic startup, device call logs, bulk contact access or background polling while inactive. Server compatibility, signing and compilation require testing.

Version 3 • Permissions & sharing
The Dashboard switches start off. Turning one on opens a system picker. Cancel leaves it off. Select photos or videos (up to 30 per picker session), audio via Files, or one contact phone number. Media and contact switches represent selected items only, not system-wide permissions. Turn a switch off to remove that selection. Pause before editing.
The Permissions tab shows selected counts, iPhone Settings, activity controls and optional local pause alerts. If iOS previously declined alerts, use Settings. Disabling history stops future recording. Clear saved history separately.
Test on an iPhone using non-sensitive samples. Cancel each picker, choose one item per category, approve, change a switch and verify consent clears. Verify disabled categories aren't shared. Check notifications with both Allow and Don't Allow. Leave the app while sharing and confirm transfers pause. Reopen and disconnect.
No Xcode compilation, live server tests or signing were performed in the packaging environment.
