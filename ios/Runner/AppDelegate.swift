import Flutter
import UIKit
import workmanager

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)

    // Sinkron latar (lib/services/background_sync.dart): engine latar memakai
    // plugin yang sama. Nama tugas = backgroundSyncTask = Info.plist
    // BGTaskSchedulerPermittedIdentifiers; harus didaftarkan sebelum aplikasi
    // selesai dibuka. iOS sendiri yang menentukan kapan tugas dijalankan.
    WorkmanagerPlugin.setPluginRegistrantCallback { registry in
      GeneratedPluginRegistrant.register(with: registry)
    }
    WorkmanagerPlugin.registerPeriodicTask(withIdentifier: "infois-sync", frequency: NSNumber(value: 15 * 60))

    // Model perangkat untuk header X-Device-Model (lib/services/device_info.dart).
    if let controller = window?.rootViewController as? FlutterViewController {
      FlutterMethodChannel(name: "id.infois/device", binaryMessenger: controller.binaryMessenger).setMethodCallHandler { call, result in
        if call.method == "model" {
          result(["manufacturer": "", "model": UIDevice.current.model])
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }

    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
