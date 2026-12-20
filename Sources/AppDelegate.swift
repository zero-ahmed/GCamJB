import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Raise Jetsam memory ceiling on jailbroken devices immediately so
        // multi-frame Bayer RAW burst stacking + HDRNet never hits OOM kills.
        let profile = DeviceCapabilities.current
        if SettingsStore.shared.raiseJetsamLimit {
            let rc = gcam_set_jetsam_limit_mb(Int32(profile.targetJetsamLimitMB))
            NSLog("[GCamJB] Device=%@ RAM=%dMB targetJetsam=%dMB rc=%d",
                  profile.machineIdentifier,
                  profile.physicalRAMMB,
                  profile.targetJetsamLimitMB,
                  rc)
        }

        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = CameraViewController()
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
