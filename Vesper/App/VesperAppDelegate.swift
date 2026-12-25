import UIKit

/// Receives background `URLSession` events for direct Downloads and hands the
/// system completion handler to the shared background transport.
final class VesperAppDelegate: NSObject, UIApplicationDelegate {
    /// Creates the background session once the app is active and registered,
    /// so pending completion events are delivered on a normal foreground launch.
    func applicationDidBecomeActive(_ application: UIApplication) {
        BackgroundDirectDownloadTransport.shared.activate()
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == BackgroundDirectDownloadTransport.sessionIdentifier else {
            completionHandler()
            return
        }
        // Store the handler before creating the session so a fast completion
        // can never miss it.
        BackgroundDirectDownloadTransport.shared.handleBackgroundEvents(
            completionHandler: completionHandler
        )
    }
}
