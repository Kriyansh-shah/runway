package com.kriyanshshah.runway

import android.content.Intent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// local_auth's biometric prompt needs a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
  companion object {
    /** From the Quick Settings tile and the pinned "Log by voice" icon. */
    const val ACTION_VOICE_ADD = "com.kriyanshshah.runway.VOICE_ADD"
  }

  private var onDeviceModel: OnDeviceModel? = null
  private var quickLog: QuickLog? = null
  private var privacy: MethodChannel? = null

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    val messenger = flutterEngine.dartExecutor.binaryMessenger
    onDeviceModel = OnDeviceModel(messenger)
    quickLog = QuickLog(applicationContext, messenger).also {
      it.handle(intent, appRunning = false)
    }
    // With the app lock on, balances stay out of Recents and screenshots.
    privacy = MethodChannel(messenger, "runway/privacy").also {
      it.setMethodCallHandler { call, result ->
        if (call.method == "setSecure") {
          if (call.arguments == true) {
            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
          } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
          }
          result.success(null)
        } else {
          result.notImplemented()
        }
      }
    }
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    quickLog?.handle(intent, appRunning = true)
  }

  override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
    onDeviceModel?.dispose()
    onDeviceModel = null
    quickLog?.dispose()
    quickLog = null
    privacy?.setMethodCallHandler(null)
    privacy = null
    super.cleanUpFlutterEngine(flutterEngine)
  }
}
