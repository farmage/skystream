package dev.akash.skystream.voice

import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.AudioRecordingConfiguration
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log

/**
 * Route readiness gate for Android TV boxes (e.g. Xiaomi TV Box / MiTV-AFKR0)
 * where `com.google.android.tv.remote.service` (`AtvRemote`) wakes the BLE
 * remote microphone asynchronously (~0.8–1.6s) AFTER `SpeechRecognizer` starts
 * recording, causing `onReadyForSpeech()` to fire while Katniss is still on
 * the dummy `IN_BUILTIN_MIC` and dropping the user's first words.
 *
 * V1.4.1b design (replaces competing probe `AudioRecord`):
 * - Opens ZERO `AudioRecord` instances — `SpeechRecognizer` (Katniss) is the
 *   sole recorder, eliminating the `state:1 -> state:0 -> state:1` teardown flap.
 * - Watches BOTH `AudioManager.AudioRecordingCallback` (direct active capture
 *   route confirmation when visible to the app) and
 *   `AudioManager.AudioDeviceCallback` (dynamic `TYPE_REMOTE_SUBMIX` with
 *   non-static address `!= "0"`, e.g. `...:ap:...`, or external BT/USB/wired mic).
 * - Applies a short [settleMs] (150ms) settle gate and re-verifies the route is
 *   still active before emitting [Outcome.READY] so AudioFlinger's
 *   `restoreRecord_l` completes before `Listening…` is shown.
 * - Bounded by [timeoutMs] (default 2000ms) so UI never hangs in `CONNECTING`.
 * - Strictly runs on the Main Looper and unregisters all callbacks on [cancel].
 */
class BleRemoteMicRouteGate(
    private val context: Context,
    private val settleMs: Long = DEFAULT_SETTLE_MS,
    private val timeoutMs: Long = DEFAULT_TIMEOUT_MS,
) {
    enum class Outcome {
        READY,
        TIMEOUT,
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val audioManager: AudioManager? =
        context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    private var active: Boolean = false
    private var startedAtMs: Long = 0L
    private var activeDeviceCallback: AudioDeviceCallback? = null
    private var activeRecordingCallback: AudioManager.AudioRecordingCallback? = null
    private var activeSettleRunnable: Runnable? = null
    private var activeTimeoutRunnable: Runnable? = null
    private var activeCallback: ((Outcome) -> Unit)? = null
    private var pendingSignalSource: String? = null

    /**
     * Restricts strict remote-route gating to Android TV devices matching
     * verified Xiaomi TV Box configurations so phones, tablets, and TVs with
     * real built-in microphones are unaffected.
     */
    fun isXiaomiRemoteSubmixQuirkDevice(): Boolean {
        val isTv = context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        if (!isTv) return false
        val manufacturer = (Build.MANUFACTURER ?: "").lowercase()
        val model = (Build.MODEL ?: "").lowercase()
        return manufacturer.contains("xiaomi") ||
            model.contains("mitv") ||
            model.contains("mibox") ||
            model.contains("mi box") ||
            model.contains("xiaomi")
    }

    fun shouldGateRoute(): Boolean = isXiaomiRemoteSubmixQuirkDevice()

    fun start(onComplete: (Outcome) -> Unit) {
        runOnMain {
            cancelInternal()

            val am = audioManager
            if (am == null) {
                onComplete(Outcome.TIMEOUT)
                return@runOnMain
            }

            active = true
            startedAtMs = SystemClock.elapsedRealtime()
            activeCallback = onComplete
            pendingSignalSource = null

            val deviceCallback = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                    if (!active || addedDevices == null) return
                    val match = addedDevices.firstOrNull { isDynamicRemoteOrExternalMic(it) }
                    if (match != null) {
                        val elapsed = SystemClock.elapsedRealtime() - startedAtMs
                        Log.i(
                            LOG_TAG,
                            "route detected via device_callback in ${elapsed}ms " +
                                "(type=${match.type}, addr=${match.address})",
                        )
                        scheduleSettle("device_callback")
                    }
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                    if (!active || removedDevices == null) return
                    if (removedDevices.any { isDynamicRemoteOrExternalMic(it) }) {
                        // Dynamic remote route dropped during settle — cancel settle and wait.
                        if (!hasActiveDynamicRemoteOrExternalMic(am)) {
                            cancelSettle()
                            Log.w(LOG_TAG, "dynamic remote route removed during settle; waiting")
                        }
                    }
                }
            }
            activeDeviceCallback = deviceCallback
            am.registerAudioDeviceCallback(deviceCallback, mainHandler)

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                val recordingCallback = object : AudioManager.AudioRecordingCallback() {
                    override fun onRecordingConfigChanged(
                        configs: MutableList<AudioRecordingConfiguration>?,
                    ) {
                        if (!active || configs == null) return
                        val match = configs
                            .mapNotNull { runCatching { it.audioDevice }.getOrNull() }
                            .firstOrNull { isDynamicRemoteOrExternalMic(it) }
                        if (match != null) {
                            val elapsed = SystemClock.elapsedRealtime() - startedAtMs
                            Log.i(
                                LOG_TAG,
                                "route confirmed via recording_callback in ${elapsed}ms " +
                                    "(type=${match.type}, addr=${match.address})",
                            )
                            scheduleSettle("recording_callback")
                        }
                    }
                }
                activeRecordingCallback = recordingCallback
                runCatching { am.registerAudioRecordingCallback(recordingCallback, mainHandler) }
            }

            // Check if a real external/dynamic route is already active right now.
            if (hasActiveDynamicRemoteOrExternalMic(am)) {
                scheduleSettle("initial_check")
            }

            val timeoutRunnable = Runnable {
                if (!active) return@Runnable
                val elapsed = SystemClock.elapsedRealtime() - startedAtMs
                Log.w(LOG_TAG, "BLE remote mic route gate timed out after ${elapsed}ms")
                finish(Outcome.TIMEOUT)
            }
            activeTimeoutRunnable = timeoutRunnable
            mainHandler.postDelayed(timeoutRunnable, timeoutMs)
        }
    }

    fun cancel() {
        runOnMain { cancelInternal() }
    }

    private fun scheduleSettle(source: String) {
        if (!active) return
        // Upgrade signal source if recording_callback arrives while settling from device_callback.
        if (pendingSignalSource != "recording_callback") {
            pendingSignalSource = source
        }
        if (activeSettleRunnable != null) return

        val runnable = Runnable {
            activeSettleRunnable = null
            if (!active) return@Runnable
            val am = audioManager
            if (am != null && hasActiveDynamicRemoteOrExternalMic(am)) {
                val elapsed = SystemClock.elapsedRealtime() - startedAtMs
                Log.i(
                    LOG_TAG,
                    "BLE remote mic route ready in ${elapsed}ms (source=$pendingSignalSource)",
                )
                finish(Outcome.READY)
            } else {
                Log.w(LOG_TAG, "route disappeared before settle completed; continuing wait")
                pendingSignalSource = null
            }
        }
        activeSettleRunnable = runnable
        mainHandler.postDelayed(runnable, settleMs)
    }

    private fun cancelSettle() {
        activeSettleRunnable?.let { mainHandler.removeCallbacks(it) }
        activeSettleRunnable = null
        pendingSignalSource = null
    }

    private fun hasActiveDynamicRemoteOrExternalMic(am: AudioManager): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            val activeConfigs = runCatching { am.activeRecordingConfigurations }.getOrNull()
            if (activeConfigs != null && activeConfigs.any { cfg ->
                    val dev = runCatching { cfg.audioDevice }.getOrNull()
                    dev != null && isDynamicRemoteOrExternalMic(dev)
                }
            ) {
                return true
            }
        }
        val inputs = runCatching { am.getDevices(AudioManager.GET_DEVICES_INPUTS) }.getOrNull()
        return inputs?.any { isDynamicRemoteOrExternalMic(it) } == true
    }

    private fun finish(outcome: Outcome) {
        val cb = activeCallback
        cancelInternal()
        cb?.invoke(outcome)
    }

    private fun cancelInternal() {
        active = false
        cancelSettle()
        activeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        activeTimeoutRunnable = null
        activeCallback = null

        activeDeviceCallback?.let { cb ->
            runCatching { audioManager?.unregisterAudioDeviceCallback(cb) }
        }
        activeDeviceCallback = null

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            activeRecordingCallback?.let { cb ->
                runCatching { audioManager?.unregisterAudioRecordingCallback(cb) }
            }
        }
        activeRecordingCallback = null
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    companion object {
        private const val LOG_TAG = "SkyVoiceRouteGate"
        const val DEFAULT_SETTLE_MS = 150L
        const val DEFAULT_TIMEOUT_MS = 2000L

        /**
         * Returns true ONLY for a real external mic OR a dynamically attached
         * `TYPE_REMOTE_SUBMIX` route (address non-blank and `!= "0"`).
         *
         * On Xiaomi TV Box (`MiTV-AFKR0`), static Port 15 `Remote Submix In`
         * with `address == "0"` is permanently listed even when capture is on
         * dummy `IN_BUILTIN_MIC`, whereas `AtvRemote` dynamically attaches
         * `address == "<id>:ap:<n>mixr:0"` only when the BLE remote mic opens.
         */
        fun isDynamicRemoteOrExternalMic(device: AudioDeviceInfo): Boolean {
            if (!device.isSource) return false
            val type = device.type
            if (type == AudioDeviceInfo.TYPE_REMOTE_SUBMIX) {
                val addr = runCatching { device.address }.getOrNull()?.trim().orEmpty()
                return addr.isNotEmpty() && addr != "0"
            }
            if (type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                type == AudioDeviceInfo.TYPE_USB_DEVICE ||
                type == AudioDeviceInfo.TYPE_USB_HEADSET ||
                type == AudioDeviceInfo.TYPE_WIRED_HEADSET
            ) {
                return true
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                type == AudioDeviceInfo.TYPE_BLE_HEADSET
            ) {
                return true
            }
            return false
        }
    }
}