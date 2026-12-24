package dev.shreeman.nitro_vani

import android.app.Activity
import android.app.Application
import android.os.Bundle
import io.flutter.embedding.engine.plugins.FlutterPlugin
import java.lang.ref.WeakReference
import nitro.vani_audio_module.VaniAudioJniBridge
import nitro.vani_permission_module.VaniPermissionJniBridge

/**
 * Host-agnostic entry point: loads the native libraries, registers the
 * generated factories, and tracks the foreground host Activity from
 * Application lifecycle callbacks so the generated bridge can expose it to
 * implementations. Uses only the FlutterPlugin surface provided by both
 * Flutter and DartNative.
 *
 * The transparent [PermissionRequestActivity] handles runtime permission
 * results; its lifecycle callbacks are ignored here so it never replaces the
 * host Activity.
 */
class NitroVaniPlugin : FlutterPlugin, Application.ActivityLifecycleCallbacks {

    companion object {
        init {
            System.loadLibrary("vani_permission")
            System.loadLibrary("vani_audio")
        }
    }

    private var application: Application? = null
    private var hostActivity: WeakReference<Activity>? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val context = binding.applicationContext
        VaniPermissionJniBridge.registerFactory({ VaniPermissionImpl() }, context)
        VaniAudioJniBridge.registerFactory({ VaniAudioImpl() }, context)
        val app = context.applicationContext as? Application ?: return
        if (application !== app) {
            application?.unregisterActivityLifecycleCallbacks(this)
            application = app
            app.registerActivityLifecycleCallbacks(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        application?.unregisterActivityLifecycleCallbacks(this)
        application = null
        if (hostActivity != null) {
            hostActivity = null
            VaniPermissionJniBridge.onActivityDetached()
            VaniAudioJniBridge.onActivityDetached()
        }
    }

    override fun onActivityResumed(activity: Activity) {
        if (activity is PermissionRequestActivity) return
        hostActivity = WeakReference(activity)
        VaniPermissionJniBridge.onActivityAttached(activity)
        VaniAudioJniBridge.onActivityAttached(activity)
    }

    override fun onActivityDestroyed(activity: Activity) {
        if (activity is PermissionRequestActivity) return
        if (hostActivity?.get() === activity) {
            hostActivity = null
            VaniPermissionJniBridge.onActivityDetached()
            VaniAudioJniBridge.onActivityDetached()
        }
    }

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
    override fun onActivityStarted(activity: Activity) {}
    override fun onActivityPaused(activity: Activity) {}
    override fun onActivityStopped(activity: Activity) {}
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
}
