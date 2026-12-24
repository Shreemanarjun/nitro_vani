package dev.shreeman.nitro_vani

import android.Manifest.permission.RECORD_AUDIO
import android.app.Activity
import android.content.pm.PackageManager
import android.os.Bundle
import androidx.core.app.ActivityCompat
import nitro.vani_permission_module.MicPermissionStatus

/**
 * Transparent, host-agnostic host for the microphone runtime permission
 * prompt. Runs under both Flutter and DartNative without relying on host
 * Activity plugin callbacks. The pending request is persisted before launch
 * and read back here, so a helper recreated in a fresh process can still
 * resolve and store the result.
 */
class PermissionRequestActivity : Activity() {

    private var handled = false
    private var token: String? = null
    private var requestCode = VaniPermissionImpl.RECORD_AUDIO_REQUEST_CODE

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        VaniPermissionImpl.ensureCoordinatorInitialized(applicationContext)
        token = intent.getStringExtra(EXTRA_TOKEN)
            ?: VaniPermissionImpl.persistedPendingToken(applicationContext)
        requestCode = VaniPermissionImpl.persistedPendingRequestCode(applicationContext)
            ?: VaniPermissionImpl.RECORD_AUDIO_REQUEST_CODE
        if (savedInstanceState != null || token == null) {
            handled = true
            if (token != null) {
                VaniPermissionImpl.onHelperCancelled(applicationContext, token)
            }
            finish()
            return
        }
        window.decorView.post {
            if (!handled && !isFinishing) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(RECORD_AUDIO),
                    requestCode,
                )
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != this.requestCode || handled) return
        handled = true
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        val status = when {
            granted -> MicPermissionStatus.GRANTED
            ActivityCompat.shouldShowRequestPermissionRationale(this, RECORD_AUDIO) ->
                MicPermissionStatus.DENIED
            else -> MicPermissionStatus.DENIEDFOREVER
        }
        VaniPermissionImpl.onHelperResult(
            applicationContext,
            requestCode,
            status,
            token,
        )
        finish()
    }

    override fun onDestroy() {
        if (!handled) {
            handled = true
            VaniPermissionImpl.onHelperCancelled(applicationContext, token)
        }
        super.onDestroy()
    }

    companion object {
        const val EXTRA_TOKEN = "dev.shreeman.nitro_vani.PERMISSION_TOKEN"
    }
}
