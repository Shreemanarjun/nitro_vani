package dev.shreeman.nitro_vani

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import nitro.vani_audio_module.VaniAudioJniBridge
import nitro.vani_permission_module.VaniPermissionJniBridge

class NitroVaniPlugin : FlutterPlugin, ActivityAware, PluginRegistry.RequestPermissionsResultListener {

    companion object {
        init {
            System.loadLibrary("vani_permission")
            System.loadLibrary("vani_audio")
            // vani_processor is pure C++ — loading triggers its auto-registration.
            System.loadLibrary("vani_processor")
            System.loadLibrary("vani_speech")
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        VaniPermissionJniBridge.registerFactory({ VaniPermissionImpl() }, binding.applicationContext)
        VaniAudioJniBridge.registerFactory({ VaniAudioImpl() }, binding.applicationContext)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {}

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        VaniPermissionJniBridge.onActivityAttached(binding.activity)
        VaniAudioJniBridge.onActivityAttached(binding.activity)
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        VaniPermissionJniBridge.onActivityDetached()
        VaniAudioJniBridge.onActivityDetached()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        VaniPermissionJniBridge.onActivityAttached(binding.activity)
        VaniAudioJniBridge.onActivityAttached(binding.activity)
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        VaniPermissionJniBridge.onActivityDetached()
        VaniAudioJniBridge.onActivityDetached()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean = VaniPermissionImpl.dispatchPermissionResult(requestCode, grantResults)
}
