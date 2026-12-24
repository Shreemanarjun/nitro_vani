package dev.shreeman.nitro_vani

import android.Manifest.permission.RECORD_AUDIO
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import java.util.UUID
import java.util.concurrent.CopyOnWriteArraySet
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import nitro.vani_permission_module.HybridVaniPermissionSpec
import nitro.vani_permission_module.MicPermissionStatus
import org.json.JSONObject

/**
 * Native implementation of HybridVaniPermissionSpec.
 *
 * The runtime permission prompt runs in [PermissionRequestActivity], a
 * transparent helper owned by this plugin, so results arrive through the
 * helper's own onRequestPermissionsResult regardless of whether the host is
 * Flutter or DartNative. Pending request state is persisted in
 * SharedPreferences before the helper starts, which keeps a recreated helper
 * consistent after process death.
 */
class VaniPermissionImpl : HybridVaniPermissionSpec {

    companion object {
        const val RECORD_AUDIO_REQUEST_CODE = 100
        const val PREFS_NAME = "nitro_vani_permission"
        private const val KEY_REQUESTED = "mic_permission_requested"
        private const val KEY_PENDING_REQUEST = "pending_permission_request"
        private const val KEY_LAST_STATUS = "last_permission_status"
        private const val REQUEST_CODE = "requestCode"
        private const val TOKEN = "token"
        private const val REQUESTED_AT = "requestedAt"
        private const val PERMISSION = "permission"

        private val instances = CopyOnWriteArraySet<VaniPermissionImpl>()
        private val requestLock = Any()
        private var pendingRequest: CompletableDeferred<MicPermissionStatus>? = null

        /** Initializes coordinator state; safe to call from a helper Activity in a fresh process. */
        @JvmStatic
        fun ensureCoordinatorInitialized(context: Context) {
            prefs(context)
        }

        private fun prefs(context: Context) = context.applicationContext
            .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

        private fun hasRequested(context: Context): Boolean =
            prefs(context).getBoolean(KEY_REQUESTED, false)

        private fun markRequested(context: Context) {
            prefs(context).edit().putBoolean(KEY_REQUESTED, true).apply()
        }

        private fun pendingRequestJson(context: Context): JSONObject? {
            val raw = prefs(context).getString(KEY_PENDING_REQUEST, null) ?: return null
            return try {
                JSONObject(raw)
            } catch (_: Exception) {
                null
            }
        }

        private fun savePendingRequest(context: Context, json: JSONObject) {
            prefs(context).edit().putString(KEY_PENDING_REQUEST, json.toString()).apply()
        }

        private fun clearPendingRequest(context: Context) {
            prefs(context).edit().remove(KEY_PENDING_REQUEST).apply()
        }

        private fun saveLastStatus(context: Context, status: MicPermissionStatus) {
            prefs(context).edit().putInt(KEY_LAST_STATUS, status.ordinal).apply()
        }

        private fun lastStatus(context: Context): MicPermissionStatus? {
            val prefs = prefs(context)
            if (!prefs.contains(KEY_LAST_STATUS)) return null
            val ordinal = prefs.getInt(KEY_LAST_STATUS, -1)
            return MicPermissionStatus.values().getOrNull(ordinal)
        }

        @JvmStatic
        fun persistedPendingToken(context: Context): String? =
            pendingRequestJson(context)?.optString(TOKEN)?.takeIf { it.isNotEmpty() }

        @JvmStatic
        fun persistedPendingRequestCode(context: Context): Int? =
            pendingRequestJson(context)?.optInt(REQUEST_CODE, -1)?.takeIf { it > 0 }

        /** Called by the helper with the resolved permission status. */
        @JvmStatic
        fun onHelperResult(
            context: Context,
            requestCode: Int,
            status: MicPermissionStatus,
            token: String?,
        ): Boolean {
            if (requestCode != RECORD_AUDIO_REQUEST_CODE) return false
            val saved = pendingRequestJson(context)
            val savedToken = saved?.optString(TOKEN)?.takeIf { it.isNotEmpty() }
            if (token != null && savedToken != null && token != savedToken) return false
            saveLastStatus(context, status)
            clearPendingRequest(context)
            instances.forEach { it.emitStatus(status) }
            val deferred = synchronized(requestLock) {
                pendingRequest.also { pendingRequest = null }
            }
            deferred?.complete(status)
            return true
        }

        /** Completes a waiting request when the helper is destroyed without a result. */
        @JvmStatic
        fun onHelperCancelled(context: Context, token: String?) {
            val saved = pendingRequestJson(context)
            val savedToken = saved?.optString(TOKEN)?.takeIf { it.isNotEmpty() }
            if (token != null && savedToken != null && token != savedToken) return
            clearPendingRequest(context)
            val status = MicPermissionStatus.DENIED
            saveLastStatus(context, status)
            instances.forEach { it.emitStatus(status) }
            val deferred = synchronized(requestLock) {
                pendingRequest.also { pendingRequest = null }
            }
            deferred?.complete(status)
        }
    }

    private val _permissionFlow = MutableSharedFlow<MicPermissionStatus>(
        replay = 1,
        onBufferOverflow = BufferOverflow.DROP_OLDEST
    )

    private fun emitStatus(status: MicPermissionStatus) {
        _permissionFlow.tryEmit(status)
    }

    override fun onAttached() {
        instances.add(this)
        _permissionFlow.tryEmit(currentPermissionStatus)
    }

    override fun onDetached() {
        instances.remove(this)
    }

    override suspend fun checkPermission(): MicPermissionStatus = currentPermissionStatus

    override suspend fun requestPermission(): MicPermissionStatus {
        val current = currentPermissionStatus
        if (current == MicPermissionStatus.GRANTED) return current

        val context = applicationContext
        val deferred: CompletableDeferred<MicPermissionStatus>
        val isNew: Boolean
        val token: String
        synchronized(requestLock) {
            val existing = pendingRequest
            if (existing != null && !existing.isCompleted) {
                deferred = existing
                isNew = false
                token = ""
            } else {
                deferred = CompletableDeferred()
                pendingRequest = deferred
                isNew = true
                token = UUID.randomUUID().toString()
            }
        }
        if (!isNew) return deferred.await()

        markRequested(context)
        savePendingRequest(
            context,
            JSONObject()
                .put(TOKEN, token)
                .put(REQUEST_CODE, RECORD_AUDIO_REQUEST_CODE)
                .put(PERMISSION, RECORD_AUDIO)
                .put(REQUESTED_AT, System.currentTimeMillis())
        )
        val intent = Intent(context, PermissionRequestActivity::class.java)
            .putExtra(PermissionRequestActivity.EXTRA_TOKEN, token)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(intent)
        } catch (_: Exception) {
            synchronized(requestLock) {
                if (pendingRequest === deferred) pendingRequest = null
            }
            clearPendingRequest(context)
            return current
        }
        return deferred.await()
    }

    override val currentPermissionStatus: MicPermissionStatus
        get() {
            val context = applicationContext
            if (ContextCompat.checkSelfPermission(context, RECORD_AUDIO) ==
                PackageManager.PERMISSION_GRANTED
            ) {
                return MicPermissionStatus.GRANTED
            }
            val act = activity
            if (act != null &&
                ActivityCompat.shouldShowRequestPermissionRationale(act, RECORD_AUDIO)
            ) {
                return MicPermissionStatus.DENIED
            }
            if (hasRequested(context)) {
                // Prefer the status the helper computed with its own rationale
                // check; fall back to deniedForever when no result was saved.
                return lastStatus(context)?.takeIf { it != MicPermissionStatus.GRANTED }
                    ?: MicPermissionStatus.DENIEDFOREVER
            }
            return MicPermissionStatus.NOTDETERMINED
        }

    override val permissionStream: Flow<MicPermissionStatus>
        get() = _permissionFlow

    override suspend fun openSettings() {
        val context = applicationContext
        val intent = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.fromParts("package", context.packageName, null),
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
    }
}
