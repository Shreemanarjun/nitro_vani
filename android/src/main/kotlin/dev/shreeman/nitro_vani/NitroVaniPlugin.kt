package dev.shreeman.nitro_vani

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import nitro.nitro_vani_module.NitroVaniJniBridge

class NitroVaniPlugin : FlutterPlugin, ActivityAware {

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
    }

    override fun onDetachedFromActivityForConfigChanges() {
        impl?.activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        impl?.activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        impl?.activity = null
    }
}
