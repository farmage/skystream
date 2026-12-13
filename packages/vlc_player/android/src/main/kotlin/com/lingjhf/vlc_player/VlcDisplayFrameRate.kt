package com.lingjhf.vlc_player

import android.app.Activity
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import android.view.Display
import kotlin.math.abs

/**
 * Matches the Android TV display refresh rate (AFR) to the playing video's
 * frame rate via `WindowManager.LayoutParams.preferredDisplayModeId`, and
 * restores the system default when playback stops or the player disposes.
 *
 * Only acts on Android TV (`FEATURE_LEANBACK`) and only switches between modes
 * that keep the panel's current physical resolution.
 */
internal class VlcDisplayFrameRate {
    data class ModeInfo(
        val modeId: Int,
        val width: Int,
        val height: Int,
        val refreshRate: Float,
    )

    /** The activity whose window mode may be switched, or null when detached. */
    var activity: Activity? = null

    private var appliedModeId: Int? = null

    /** Switches the display to the best mode matching [videoFps], if any. */
    fun apply(videoFps: Float) {
        val currentActivity = activity ?: return
        if (!currentActivity.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)) {
            return
        }
        val window = currentActivity.window ?: return
        val display = currentDisplay(currentActivity) ?: return
        val activeMode = display.mode ?: return
        val modes = display.supportedModes.map {
            ModeInfo(it.modeId, it.physicalWidth, it.physicalHeight, it.refreshRate)
        }
        val bestModeId = selectBestModeId(
            targetFps = videoFps,
            currentWidth = activeMode.physicalWidth,
            currentHeight = activeMode.physicalHeight,
            modes = modes,
        ) ?: return

        if (bestModeId == appliedModeId) {
            return
        }

        val attrs = window.attributes
        attrs.preferredDisplayModeId = bestModeId
        window.attributes = attrs
        appliedModeId = bestModeId

        val chosenRate = modes.firstOrNull { it.modeId == bestModeId }?.refreshRate
        Log.i(TAG, "AFR: video=${videoFps}fps -> modeId=$bestModeId (${chosenRate}Hz)")
    }

    /** Restores the system's default display mode. */
    fun reset() {
        if (appliedModeId == null) {
            return
        }
        val window = activity?.window
        if (window != null) {
            val attrs = window.attributes
            attrs.preferredDisplayModeId = 0
            window.attributes = attrs
            Log.i(TAG, "AFR: reset to default display mode")
        }
        appliedModeId = null
    }

    private fun currentDisplay(activity: Activity): Display? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            activity.display
        } else {
            @Suppress("DEPRECATION")
            activity.windowManager.defaultDisplay
        }
    }

    companion object {
        private const val TAG = "VlcDisplayFrameRate"

        /**
         * Pure mode selector (tested on JVM without Android framework).
         *
         * Keeps the current physical resolution and prefers:
         * 1. Exact refresh rate match (within 0.08 Hz — distinguishes 23.976 vs 24.00).
         * 2. Integer multiple 2x..5x (within 0.12 Hz — e.g. 25 fps -> 50 Hz).
         * 3. Close fallback (within 0.15 Hz — e.g. 23.976 fps -> 24.00 Hz).
         */
        internal fun selectBestModeId(
            targetFps: Float,
            currentWidth: Int,
            currentHeight: Int,
            modes: List<ModeInfo>,
        ): Int? {
            if (!targetFps.isFinite() || targetFps < 15f || targetFps > 125f) {
                return null
            }
            val sameRes = modes.filter {
                it.width == currentWidth && it.height == currentHeight && it.refreshRate > 0f
            }
            if (sameRes.isEmpty()) {
                return null
            }

            // Tier 1: exact match (within 0.08 Hz).
            sameRes
                .filter { abs(it.refreshRate - targetFps) <= 0.08f }
                .minByOrNull { abs(it.refreshRate - targetFps) }
                ?.let { return it.modeId }

            // Tier 2: integer multiple (2x..5x) within 0.12 Hz.
            var bestMultiple: ModeInfo? = null
            var bestMultipleDiff = Float.MAX_VALUE
            for (mode in sameRes) {
                for (mult in 2..5) {
                    val diff = abs(mode.refreshRate - targetFps * mult)
                    if (diff <= 0.12f && diff < bestMultipleDiff) {
                        bestMultipleDiff = diff
                        bestMultiple = mode
                    }
                }
            }
            if (bestMultiple != null) {
                return bestMultiple.modeId
            }

            // Tier 3: close fallback within 0.15 Hz (e.g. 23.976 -> 24.00 if 23.976 absent).
            sameRes
                .filter { abs(it.refreshRate - targetFps) <= 0.15f }
                .minByOrNull { abs(it.refreshRate - targetFps) }
                ?.let { return it.modeId }

            return null
        }
    }
}
