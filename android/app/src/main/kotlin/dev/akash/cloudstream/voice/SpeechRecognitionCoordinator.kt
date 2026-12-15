package dev.akash.skystream.voice

import android.Manifest
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import dev.akash.skystream.BuildConfig
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

/**
 * Coordinates direct [SpeechRecognizer] sessions on Android / Android TV,
 * bypassing OEM/Katniss broken `VoiceInputActivity` UI wrappers while keeping
 * the platform's Bluetooth remote microphone audio path (e.g. Katniss
 * RecognitionService).
 *
 * Lifecycle guarantees:
 * - Strictly runs on the Main Looper.
 * - One fresh [SpeechRecognizer] instance per session; always destroyed on
 *   final result, error, cancel, [onActivityStop], or [dispose].
 * - Never copies raw audio buffers to Flutter (`onBufferReceived` ignored).
 * - Preserves the V1.2.1/V1.3.1 single-slot ready/ACK handshake.
 * - Never auto-bypasses an explicit `RECORD_AUDIO` permission denial.
 * - V1.4.1b: Zero-conflict BLE remote mic route gate on Xiaomi TV Box
 *   (`AudioDeviceCallback` + `AudioRecordingCallback` + settle gate) so
 *   `Listening…` activates only after Katniss's own remote route is live.
 * - V1.4.2: Bilingual Auto (`ru-RU` + `en-US`) via Katniss
 *   `com.google.recognition.extra.ADDITIONAL_LANGUAGES` (`String[]`), kept
 *   strictly separate from explicit single-language selections.
 */
class SpeechRecognitionCoordinator(
    private val activity: FragmentActivity,
    private val messengerProvider: () -> BinaryMessenger?,
    private val requestAudioPermission: () -> Unit,
) {
    private data class PendingVoiceResult(
        val requestId: String,
        val query: String,
    )

    private data class ResolvedRecognitionLanguages(
        val primaryLanguageTag: String,
        val additionalLanguageTags: Array<String>,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val routeGate = BleRemoteMicRouteGate(activity)
    private var recognizer: SpeechRecognizer? = null
    private var state: VoiceRecognitionState = VoiceRecognitionState.IDLE
    private var activeSessionId: String? = null
    private var isRouteGated: Boolean = false
    private var readyForSpeechReceived: Boolean = false
    private var routeGateConfirmed: Boolean = false
    private var pendingConfigAfterPermission: SpeechRecognitionConfig? = null
    private var pendingVoiceResult: PendingVoiceResult? = null
    private var preferredLanguageTag: String? = null
    private var voiceChannelReady: Boolean = false
    private var lastRmsEmitMs: Long = 0L

    fun setPreferredLanguageTag(languageTag: String?) {
        runOnMain {
            preferredLanguageTag = languageTag?.trim()?.takeIf { it.isNotEmpty() }
        }
    }

    fun isAvailable(): Boolean {
        if (SpeechRecognizer.isRecognitionAvailable(activity)) return true
        return resolveKatnissServiceComponent() != null
    }

    fun onChannelReady() {
        runOnMain {
            voiceChannelReady = true
            deliverPendingVoiceResult()
        }
    }

    fun onEngineDetached() {
        runOnMain {
            voiceChannelReady = false
        }
    }

    fun acknowledgeResult(requestId: String?) {
        if (requestId.isNullOrBlank()) return
        runOnMain {
            if (pendingVoiceResult?.requestId == requestId) {
                pendingVoiceResult = null
            }
        }
    }

    fun start(
        config: SpeechRecognitionConfig = SpeechRecognitionConfig(),
        forceRestart: Boolean = false,
    ): Boolean {
        if (!isAvailable()) {
            emitError("unavailable")
            return false
        }

        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { startInternal(config, forceRestart) }
            return true
        }
        return startInternal(config, forceRestart)
    }

    fun restart(config: SpeechRecognitionConfig = SpeechRecognitionConfig()): Boolean =
        start(config = config, forceRestart = true)

    private fun startInternal(
        config: SpeechRecognitionConfig,
        forceRestart: Boolean,
    ): Boolean {
        if (pendingVoiceResult != null) {
            emitError("previous_result_pending")
            return false
        }
        if (state == VoiceRecognitionState.PERMISSION_REQUESTING) {
            return false
        }

        if (recognizer != null || isActiveState(state)) {
            if (!forceRestart) {
                emitError("busy")
                return false
            }
            teardownRecognizer(cancelFirst = true)
        }

        val hasPermission = ContextCompat.checkSelfPermission(
            activity,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED

        if (!hasPermission) {
            pendingConfigAfterPermission = config
            updateState(VoiceRecognitionState.PERMISSION_REQUESTING)
            requestAudioPermission()
            return true
        }

        return beginRecognitionSession(config)
    }

    fun onPermissionResult(granted: Boolean) {
        runOnMain {
            val config = pendingConfigAfterPermission
            pendingConfigAfterPermission = null
            if (!granted) {
                updateState(VoiceRecognitionState.ERROR)
                emitError("permission_denied")
                return@runOnMain
            }
            if (config != null) {
                beginRecognitionSession(config)
            } else {
                updateState(VoiceRecognitionState.IDLE)
            }
        }
    }

    fun cancel() {
        runOnMain {
            val sessionId = activeSessionId
            val wasActive = recognizer != null ||
                isActiveState(state) ||
                state == VoiceRecognitionState.ERROR
            pendingConfigAfterPermission = null
            teardownRecognizer(cancelFirst = true)
            updateState(VoiceRecognitionState.IDLE)
            if (wasActive) {
                invokeChannel(
                    "onVoiceCancelled",
                    mapOf("requestId" to (sessionId ?: "")),
                )
            }
        }
    }

    fun onActivityStop() {
        runOnMain {
            if (state != VoiceRecognitionState.PERMISSION_REQUESTING) {
                pendingConfigAfterPermission = null
            }
            if (recognizer != null || isActiveState(state)) {
                val sessionId = activeSessionId
                teardownRecognizer(cancelFirst = true)
                updateState(VoiceRecognitionState.IDLE)
                invokeChannel(
                    "onVoiceCancelled",
                    mapOf("requestId" to (sessionId ?: "")),
                )
            }
        }
    }

    fun dispose() {
        runOnMain {
            pendingConfigAfterPermission = null
            teardownRecognizer(cancelFirst = true)
            voiceChannelReady = false
            state = VoiceRecognitionState.IDLE
        }
    }

    private fun beginRecognitionSession(config: SpeechRecognitionConfig): Boolean {
        val sessionId = UUID.randomUUID().toString()
        val gated = routeGate.shouldGateRoute()
        return launchSpeechRecognizer(
            sessionId = sessionId,
            config = config,
            gated = gated,
        )
    }

    private fun launchSpeechRecognizer(
        sessionId: String,
        config: SpeechRecognitionConfig,
        gated: Boolean,
    ): Boolean {
        val instance = createRecognizer()
        if (instance == null) {
            activeSessionId = null
            updateState(VoiceRecognitionState.ERROR)
            emitError("unavailable")
            return false
        }

        recognizer = instance
        activeSessionId = sessionId
        lastRmsEmitMs = 0L
        isRouteGated = gated
        readyForSpeechReceived = false
        routeGateConfirmed = !gated

        updateState(
            if (gated) VoiceRecognitionState.CONNECTING else VoiceRecognitionState.STARTING,
        )

        if (gated) {
            routeGate.start { outcome ->
                if (activeSessionId != sessionId) return@start
                routeGateConfirmed = true
                if (readyForSpeechReceived && state == VoiceRecognitionState.CONNECTING) {
                    Log.i(LOG_TAG, "route gate outcome=$outcome -> transitioning to LISTENING")
                    updateState(VoiceRecognitionState.LISTENING)
                }
            }
        }

        instance.setRecognitionListener(createListener(sessionId))

        val isKatniss = isKatnissRecognitionService()
        val resolvedLanguages = resolveRecognitionLanguages(config)
        val katnissAdditional = if (isKatniss) {
            resolvedLanguages.additionalLanguageTags
        } else {
            emptyArray()
        }
        Log.i(
            LOG_TAG,
            "startListening katniss=$isKatniss primary=${resolvedLanguages.primaryLanguageTag} " +
                "additional=${katnissAdditional.joinToString(",")}",
        )

        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
            )
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, config.partialResults)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, config.maxResults)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, config.preferOffline)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, activity.packageName)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, resolvedLanguages.primaryLanguageTag)
            putExtra(
                RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE,
                resolvedLanguages.primaryLanguageTag,
            )
            putExtra(RecognizerIntent.EXTRA_ONLY_RETURN_LANGUAGE_PREFERENCE, false)
            if (katnissAdditional.isNotEmpty()) {
                // V1.4-03: Proprietary Katniss extra — only passed when Katniss
                // is the active RecognitionService (verified via classes2.dex:
                // Intent.getStringArrayExtra("com.google.recognition.extra.ADDITIONAL_LANGUAGES")).
                putExtra(
                    KATNISS_EXTRA_ADDITIONAL_LANGUAGES,
                    katnissAdditional,
                )
            }
        }

        return try {
            instance.startListening(intent)
            true
        } catch (e: SecurityException) {
            teardownRecognizer(cancelFirst = false)
            updateState(VoiceRecognitionState.ERROR)
            emitError("permission_denied")
            false
        } catch (e: RuntimeException) {
            teardownRecognizer(cancelFirst = false)
            updateState(VoiceRecognitionState.ERROR)
            emitError("start_failed")
            false
        }
    }

    /**
     * Strictly separates explicit single-language selection from Auto (RU+EN):
     * - Explicit mode (RU / EN / ES / DE / FR): sends only that language tag.
     * - V1.4-02 Auto mode (`languageTag == null`): fixed bilingual `ru-RU` +
     *   `en-US` pair matching the `Auto (RU+EN)` UI label rather than relying
     *   on `Locale.getDefault()`.
     */
    private fun resolveRecognitionLanguages(
        config: SpeechRecognitionConfig,
    ): ResolvedRecognitionLanguages {
        val explicit = (config.languageTag ?: preferredLanguageTag)
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
        if (explicit != null) {
            return ResolvedRecognitionLanguages(
                primaryLanguageTag = explicit,
                additionalLanguageTags = emptyArray(),
            )
        }

        return ResolvedRecognitionLanguages(
            primaryLanguageTag = "ru-RU",
            additionalLanguageTags = arrayOf("en-US"),
        )
    }

    private fun isKatnissRecognitionService(): Boolean {
        val defaultService = runCatching {
            Settings.Secure.getString(
                activity.contentResolver,
                "voice_recognition_service",
            )
        }.getOrNull()
        if (!defaultService.isNullOrBlank()) {
            return defaultService.startsWith("$KATNISS_PACKAGE/")
        }
        return resolveKatnissServiceComponent() != null
    }

    private fun createRecognizer(): SpeechRecognizer? {
        val defaultService = runCatching {
            Settings.Secure.getString(
                activity.contentResolver,
                "voice_recognition_service",
            )
        }.getOrNull()

        if (BuildConfig.DEBUG) {
            Log.d(LOG_TAG, "binding SpeechRecognizer defaultService=$defaultService")
        }

        if (SpeechRecognizer.isRecognitionAvailable(activity)) {
            return runCatching {
                SpeechRecognizer.createSpeechRecognizer(activity)
            }.getOrNull()
        }

        val katniss = resolveKatnissServiceComponent() ?: return null
        return runCatching {
            SpeechRecognizer.createSpeechRecognizer(activity, katniss)
        }.getOrNull()
    }

    private fun resolveKatnissServiceComponent(): ComponentName? {
        val component = ComponentName(KATNISS_PACKAGE, KATNISS_RECOGNITION_SERVICE)
        val probe = Intent("android.speech.RecognitionService").setComponent(component)
        val resolved = activity.packageManager.resolveService(probe, 0)
        return if (resolved != null) component else null
    }

    private fun createListener(sessionId: String): RecognitionListener =
        object : RecognitionListener {
            private fun isCurrentSession(): Boolean = activeSessionId == sessionId

            override fun onReadyForSpeech(params: Bundle?) {
                if (!isCurrentSession()) return
                readyForSpeechReceived = true
                if (!isRouteGated || routeGateConfirmed) {
                    updateState(VoiceRecognitionState.LISTENING)
                } else {
                    Log.i(LOG_TAG, "onReadyForSpeech received; holding CONNECTING until remote route is live")
                }
            }

            override fun onBeginningOfSpeech() {
                if (!isCurrentSession()) return
                if (state == VoiceRecognitionState.CONNECTING) {
                    routeGate.cancel()
                    routeGateConfirmed = true
                }
                if (state != VoiceRecognitionState.LISTENING) {
                    updateState(VoiceRecognitionState.LISTENING)
                }
            }

            override fun onRmsChanged(rmsdB: Float) {
                if (!isCurrentSession() || state != VoiceRecognitionState.LISTENING) return
                val now = SystemClock.elapsedRealtime()
                if (now - lastRmsEmitMs < RMS_THROTTLE_MS) return
                lastRmsEmitMs = now
                invokeChannel("onVoiceLevelChanged", mapOf("rmsDb" to rmsdB.toDouble()))
            }

            override fun onBufferReceived(buffer: ByteArray?) {
                // Intentionally ignored: never copy raw audio buffers into Dart.
            }

            override fun onEndOfSpeech() {
                if (!isCurrentSession()) return
                updateState(VoiceRecognitionState.PROCESSING)
            }

            override fun onError(error: Int) {
                if (!isCurrentSession()) return
                val mapped = mapErrorCode(error)
                teardownRecognizer(cancelFirst = false)
                updateState(VoiceRecognitionState.ERROR)
                emitError(mapped)
            }

            override fun onResults(results: Bundle?) {
                if (!isCurrentSession()) return
                val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                val query = matches?.firstOrNull()?.trim()?.takeIf { it.isNotEmpty() }
                teardownRecognizer(cancelFirst = false)

                if (query == null) {
                    updateState(VoiceRecognitionState.ERROR)
                    emitError("no_match")
                    return
                }

                updateState(VoiceRecognitionState.IDLE)
                if (pendingVoiceResult == null) {
                    pendingVoiceResult = PendingVoiceResult(
                        requestId = sessionId,
                        query = query,
                    )
                }
                if (voiceChannelReady) {
                    deliverPendingVoiceResult()
                }
            }

            override fun onPartialResults(partialResults: Bundle?) {
                if (!isCurrentSession()) return
                val matches = partialResults?.getStringArrayList(
                    SpeechRecognizer.RESULTS_RECOGNITION,
                )
                val text = matches?.firstOrNull()?.trim() ?: return
                if (text.isNotEmpty()) {
                    if (state == VoiceRecognitionState.CONNECTING) {
                        routeGate.cancel()
                        routeGateConfirmed = true
                        updateState(VoiceRecognitionState.LISTENING)
                    }
                    invokeChannel("onVoicePartialResult", mapOf("text" to text))
                }
            }

            override fun onEvent(eventType: Int, params: Bundle?) {}
        }

    private fun teardownRecognizer(cancelFirst: Boolean) {
        routeGate.cancel()
        isRouteGated = false
        readyForSpeechReceived = false
        routeGateConfirmed = false
        val current = recognizer
        recognizer = null
        activeSessionId = null
        if (current != null) {
            runCatching { current.setRecognitionListener(null) }
            if (cancelFirst) {
                runCatching { current.cancel() }
            }
            runCatching { current.destroy() }
        }
    }

    private fun deliverPendingVoiceResult() {
        val pending = pendingVoiceResult ?: return
        if (!voiceChannelReady) return
        invokeChannel(
            "onVoiceResult",
            mapOf(
                "requestId" to pending.requestId,
                "query" to pending.query,
                "source" to "speech_recognizer",
            ),
        )
    }

    private fun updateState(newState: VoiceRecognitionState) {
        state = newState
        invokeChannel(
            "onVoiceStateChanged",
            mapOf("state" to newState.wireValue),
        )
    }

    private fun emitError(errorCode: String) {
        invokeChannel(
            "onVoiceError",
            mapOf("errorCode" to errorCode),
        )
    }

    private fun invokeChannel(method: String, arguments: Any?) {
        val messenger = messengerProvider() ?: return
        if (!voiceChannelReady) return
        MethodChannel(messenger, VOICE_CHANNEL).invokeMethod(method, arguments)
    }

    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            mainHandler.post(block)
        }
    }

    private fun isActiveState(s: VoiceRecognitionState): Boolean =
        s == VoiceRecognitionState.CONNECTING ||
            s == VoiceRecognitionState.STARTING ||
            s == VoiceRecognitionState.LISTENING ||
            s == VoiceRecognitionState.PROCESSING

    private fun mapErrorCode(error: Int): String = when (error) {
        SpeechRecognizer.ERROR_AUDIO -> "audio"
        SpeechRecognizer.ERROR_CLIENT -> "client"
        SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> "permission_denied"
        SpeechRecognizer.ERROR_NETWORK,
        SpeechRecognizer.ERROR_NETWORK_TIMEOUT -> "network"
        SpeechRecognizer.ERROR_NO_MATCH -> "no_match"
        SpeechRecognizer.ERROR_RECOGNIZER_BUSY -> "busy"
        SpeechRecognizer.ERROR_SERVER -> "server"
        SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> "timeout"
        else -> "unknown"
    }

    companion object {
        const val VOICE_CHANNEL = "dev.akash.skystream/voice"
        private const val LOG_TAG = "SkyVoice"
        private const val RMS_THROTTLE_MS = 65L
        private const val KATNISS_PACKAGE = "com.google.android.katniss"
        private const val KATNISS_RECOGNITION_SERVICE =
            "com.google.android.apps.tvsearch.voice.recognition.KatnissRecognitionService"
        private const val KATNISS_EXTRA_ADDITIONAL_LANGUAGES =
            "com.google.recognition.extra.ADDITIONAL_LANGUAGES"
    }
}