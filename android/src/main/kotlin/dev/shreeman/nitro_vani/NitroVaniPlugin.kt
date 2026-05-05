package dev.shreeman.nitro_vani

import io.flutter.embedding.engine.plugins.FlutterPlugin
import nitro.nitro_vani_module.NitroVaniJniBridge

class NitroVaniPlugin : FlutterPlugin {

    companion object {
        init { System.loadLibrary("nitro_vani") }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        NitroVaniJniBridge.register(
            NitroVaniImpl(binding.applicationContext)
        )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {}
}