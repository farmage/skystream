package dev.akash.skystream.voice

import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioRouting
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Controlled BLE remote microphone pre-warmer for Android TV boxes (e.g. Xiaomi
 * TV Box / MiTV-AFKR0) where `com.google.android.tv.remote.service` wakes the
 * Bluetooth remote and attaches `TYPE_REMOTE_SUBMIX` asynchronously 0.8–2.1s
 * after recording begins, causing initial spoken words to be dropped when
 * `SpeechRecognizer` starts on the dummy `IN_BUILTIN_MIC`.
 *
 * Strict invariants (V1.4.1):
 * - Runs only after `RECORD_AUDIO` permission is granted.
 * - At most one active probe at a time.
 * - Bounded by [timeoutMs] (default 2200ms).
 * - Never copies or emits raw audio buffers to Flutter.
 * - Confirms readiness via `AudioManager.AudioDeviceCallback`,
 *   `AudioRouting.OnRoutingChangedListener`, AND `AudioRecord.routedDevice`.
 * - Always calls `stop()` and `release()` BEFORE invoking [onComplete] or on
 *   cancellation.
 */
class BleRemoteMicPreWarmer(
    private val context: Context,
    private val timeoutMs: Long = DEFAULT_TIMEOUT_MS,
) {
    enum class Outcome {
        READY,
        TIMEOUT_NO_REMOTE_ROUTE,
        FAILED,
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val audioManager: AudioManager? =
        context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    private var activeRecord: AudioRecord? = null
    private var activeDeviceCallback: AudioDeviceCallback? = null
    private var activeRoutingListener: AudioRouting.OnRoutingChangedListener? = null
    private var activePollRunnable: Runnable? = null
    private var activeTimeoutRunnable: Runnable? = null
    private var activeCallback: ((Outcome) -> Unit)? = null
    private var readerRunning: AtomicBoolean? = null
    private var readerThread: Thread? = null
    private var startedAtMs: Long = 0L

    /**
     * Device quirk policy: restricts strict remote-route pre-warm to Android TV
     * devices matching verified Xiaomi TV Box configurations so phones, tablets,
     * and TVs with real built-in microphones are unaffected.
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

    /**
     * Returns true when a real remote/external capture route is already active
     * (so `SpeechRecognizer` can bind immediately without waiting).
     */
    fun hasActiveRemoteOrExternalMic(): Boolean {
        val am = audioManager ?: return false
        val inputs = am.getDevices(AudioManager.GET_DEVICES_INPUTS)
        return inputs.any { it.isSource && isValidRemoteOrExternalMicType(it.type) }
    }

    /**
     * Returns true when this device requires BLE remote pre-warm before
     * starting `SpeechRecognizer`.
     */
    fun shouldPreWarm(): Boolean {
        if (!isXiaomiRemoteSubmixQuirkDevice()) return false
        if (hasActiveRemoteOrExternalMic()) return false
        return true
    }

    @SuppressLint("MissingPermission")
    fun warmUp(onComplete: (Outcome) -> Unit) {
        runOnMain {
            cancelInternal()

            val am = audioManager
            if (am == null) {
                onComplete(Outcome.FAILED)
                return@runOnMain
            }

            if (hasActiveRemoteOrExternalMic()) {
                onComplete(Outcome.READY)
                return@runOnMain
            }

            val minBuf = AudioRecord.getMinBufferSize(
                SAMPLE_RATE_HZ,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            if (minBuf <= 0) {
                onComplete(Outcome.FAILED)
                return@runOnMain
            }

            val record = try {
                AudioRecord(
                    MediaRecorder.AudioSource.VOICE_RECOGNITION,
                    SAMPLE_RATE_HZ,
                    AudioFormat.CHANNEL_IN_MONO,
                    AudioFormat.ENCODING_PCM_16BIT,
                    minBuf * 2,
                )
            } catch (e: SecurityException) {
                Log.w(LOG_TAG, "pre-warm AudioRecord permission error: ${e.message}")
                onComplete(Outcome.FAILED)
                return@runOnMain
            } catch (e: RuntimeException) {
                Log.w(LOG_TAG, "pre-warm AudioRecord init error: ${e.message}")
                onComplete(Outcome.FAILED)
                return@runOnMain
            }

            if (record.state != AudioRecord.STATE_INITIALIZED) {
                runCatching { record.release() }
                onComplete(Outcome.FAILED)
                return@runOnMain
            }

            activeRecord = record
            activeCallback = onComplete
            startedAtMs = SystemClock.elapsedRealtime()

            val routingListener = AudioRouting.OnRoutingChangedListener {
                mainHandler.post { checkReadyAndFinish() }
            }
            activeRoutingListener = routingListener
            runCatching { record.addOnRoutingChangedListener(routingListener, mainHandler) }

            val deviceCallback = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                    if (addedDevices?.any { it.isSource && isValidRemoteOrExternalMicType(it.type) } == true) {
                        checkReadyAndFinish()
                    }
                }
            }
            activeDeviceCallback = deviceCallback
            am.registerAudioDeviceCallback(deviceCallback, mainHandler)

            try {
                record.startRecording()
            } catch (e: RuntimeException) {
                Log.w(LOG_TAG, "pre-warm startRecording failed: ${e.message}")
                finish(Outcome.FAILED)
                return@runOnMain
            }

            // Pump minimal discarded reads on a daemon thread so AudioFlinger
            // actually opens the capture stream and triggers AtvRemote BLE wake
            // (AudioRecord.restoreRecord_l also fires from obtainBuffer during read).
            val running = AtomicBoolean(true)
            readerRunning = running
            val thread = Thread(
                {
                    val discard = ShortArray(320) // 20ms @ 16kHz, never leaves native thread
                    while (running.get()) {
                        val read = runCatching { record.read(discard, 0, discard.size) }
                            .getOrDefault(-1)
                        if (read < 0) break
                    }
                },
                "SkyVoicePreWarm",
            ).apply { isDaemon = true }
            readerThread = thread
            thread.start()

            val pollRunnable = object : Runnable {
                override fun run() {
                    if (activeRecord !== record) return
                    if (!checkReadyAndFinish()) {
                        mainHandler.postDelayed(this, POLL_INTERVAL_MS)
                    }
                }
            }
            activePollRunnable = pollRunnable
            mainHandler.postDelayed(pollRunnable, POLL_INTERVAL_MS)

            val timeoutRunnable = Runnable {
                if (activeRecord !== record) return@Runnable
                val elapsed = SystemClock.elapsedRealtime() - startedAtMs
                Log.w(LOG_TAG, "BLE remote mic pre-warm timed out after ${elapsed}ms")
                finish(Outcome.TIMEOUT_NO_REMOTE_ROUTE)
            }
            activeTimeoutRunnable = timeoutRunnable
            mainHandler.postDelayed(timeoutRunnable, timeoutMs)
        }
    }

    fun cancel() {
        runOnMain { cancelInternal() }
    }

    private fun checkReadyAndFinish(): Boolean {
        val record = activeRecord ?: return false
        if (isRemoteMicRouted(record)) {
            val elapsed = SystemClock.elapsedRealtime() - startedAtMs
            val routedType = runCatching { record.routedDevice?.type }.getOrNull()
            Log.i(LOG_TAG, "BLE remote mic ready in ${elapsed}ms (routedType=$routedType)")
            finish(Outcome.READY)
            return true
        }
        return false
    }

    private fun isRemoteMicRouted(record: AudioRecord): Boolean {
        val routed = runCatching { record.routedDevice }.getOrNull()
        if (routed != null && routed.isSource && isValidRemoteOrExternalMicType(routed.type)) {
            return true
        }
        return false
    }

    private fun finish(outcome: Outcome) {
        val cb = activeCallback
        cancelInternal()
        cb?.invoke(outcome)
    }

    private fun cancelInternal() {
        activePollRunnable?.let { mainHandler.removeCallbacks(it) }
        activePollRunnable = null
        activeTimeoutRunnable?.let { mainHandler.removeCallbacks(it) }
        activeTimeoutRunnable = null
        activeCallback = null

        activeDeviceCallback?.let { cb ->
            runCatching { audioManager?.unregisterAudioDeviceCallback(cb) }
        }
        activeDeviceCallback = null

        val record = activeRecord
        activeRecord = null
        val routingListener = activeRoutingListener
        activeRoutingListener = null

        readerRunning?.set(false)
        readerRunning = null

        if (record != null) {
            if (routingListener != null) {
                runCatching { record.removeOnRoutingChangedListener(routingListener) }
            }
            runCatching { record.stop() }
        }

        val thread = readerThread
        readerThread = null
        if (thread != null && thread !== Thread.currentThread()) {
            runCatching { thread.join(120L) }
        }

        if (record != null) {
            runCatching { record.release() }
        }
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    companion object {
        private const val LOG_TAG = "SkyVoicePreWarm"
        private const val SAMPLE_RATE_HZ = 16000
        private const val POLL_INTERVAL_MS = 50L
        const val DEFAULT_TIMEOUT_MS = 2200L

        fun isValidRemoteOrExternalMicType(deviceType: Int): Boolean {
            if (deviceType == AudioDeviceInfo.TYPE_REMOTE_SUBMIX ||
                deviceType == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                deviceType == AudioDeviceInfo.TYPE_USB_DEVICE ||
                deviceType == AudioDeviceInfo.TYPE_USB_HEADSET ||
                deviceType == AudioDeviceInfo.TYPE_WIRED_HEADSET
            ) {
                return true
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                deviceType == AudioDeviceInfo.TYPE_BLE_HEADSET
            ) {
                return true
            }
            return false
        }
    }
}