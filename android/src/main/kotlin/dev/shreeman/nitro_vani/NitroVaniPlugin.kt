package dev.shreeman.nitro_vani

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import nitro.nitro_vani_module.NitroVaniJniBridge

class NitroVaniPlugin : FlutterPlugin, ActivityAware, PluginRegistry.RequestPermissionsResultListener {

    private var impl: NitroVaniImpl? = null

    companion object {
        init { System.loadLibrary("nitro_vani") }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        impl = NitroVaniImpl(binding.applicationContext)
        NitroVaniJniBridge.register(impl!!)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        impl = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        impl?.activity = binding.activity
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        impl?.activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        impl?.activity = binding.activity
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        impl?.activity = null
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
        return impl?.onPermissionResult(requestCode, grantResults) ?: false
    }
}
