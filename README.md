# Bunloop Mobile Push for iOS

Use iOS 16 or later. In Xcode, select **Add Package Dependencies** and enter `https://github.com/Zonalds/bunloop-mobile-push.git`. Choose **Exact Version** and enter `0.1.0-beta.1`. Add the `BunloopMobilePush` product to your app target.

For push delivery, use an entitled iOS build. Enable **Push Notifications** in Signing & Capabilities and connect APNs in **Settings → Channels → Mobile push** with the matching bundle ID, Team ID, Key ID and signing key. Copy the Public App ID.

## Connect the signed-in recipient

```swift
import BunloopMobilePush
import Foundation

let push = try BunloopMobilePush(appId: "YOUR_APP_ID") { challenge in
    try await issuePushAssertion(challenge)
}
```

`issuePushAssertion` calls your authenticated app backend and returns its Bunloop assertion. Ask from your notification opt-in UI with `try await BunloopPushPermission.request()`. On launch or resume use `await BunloopPushPermission.status()`. When `BunloopPushPermission.canReceive(status)` is true, call `BunloopPushPermission.registerWithAPNs()` and forward the current token from your app delegate.

```swift
func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
) {
    Task {
        do { try await push.register(deviceToken: deviceToken) }
        catch { reportPushError(error) }
    }
}
```

Forward failures from `didFailToRegisterForRemoteNotificationsWithError` to your app’s diagnostics. If authorization is denied or revoked, call `try await push.unregister()`. APNs can return a token with a new length or rotate it. Forward the original `Data` bytes each time.

Keep your app’s `UNUserNotificationCenterDelegate`. Decide whether to show a banner in `willPresent`. In `didReceive`, check for `UNNotificationDefaultActionIdentifier` and pass `response.notification.request.content.userInfo` to `BunloopMobilePush.notificationPath`. Open the route after your signed-in UI is ready and complete the callback. Background alerts appear at the OS’s discretion.

Await `try await push.signOut()` before clearing the host session. Create a fresh client for the next sign-in. Use **Test a device** in Bunloop to check an enrolled iPhone with the app in the background. Check Settings and Focus if the provider accepts the test and the banner is hidden.

[APNs registration](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns) · [Bunloop setup](https://app.bunloop.com/docs/mobile-push)
