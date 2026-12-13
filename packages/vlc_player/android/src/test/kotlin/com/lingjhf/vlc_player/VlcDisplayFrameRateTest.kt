package com.lingjhf.vlc_player

import com.lingjhf.vlc_player.VlcDisplayFrameRate.ModeInfo
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class VlcDisplayFrameRateTest {
    private val samsungTvModes = listOf(
        ModeInfo(modeId = 1, width = 1920, height = 1080, refreshRate = 59.94006f),
        ModeInfo(modeId = 22, width = 1920, height = 1080, refreshRate = 60.000004f),
        ModeInfo(modeId = 23, width = 1920, height = 1080, refreshRate = 50.0f),
        ModeInfo(modeId = 24, width = 1920, height = 1080, refreshRate = 29.97003f),
        ModeInfo(modeId = 25, width = 1920, height = 1080, refreshRate = 30.000002f),
        ModeInfo(modeId = 26, width = 1920, height = 1080, refreshRate = 25.0f),
        ModeInfo(modeId = 27, width = 1920, height = 1080, refreshRate = 23.976025f),
        ModeInfo(modeId = 28, width = 1920, height = 1080, refreshRate = 24.000002f),
        ModeInfo(modeId = 29, width = 1280, height = 720, refreshRate = 23.976025f),
    )

    @Test
    fun selectsExact23976ModeOver24() {
        val modeId = VlcDisplayFrameRate.selectBestModeId(
            targetFps = 24000f / 1001f,
            currentWidth = 1920,
            currentHeight = 1080,
            modes = samsungTvModes,
        )
        assertEquals(27, modeId)
    }

    @Test
    fun selectsExact24ModeOver23976() {
        val modeId = VlcDisplayFrameRate.selectBestModeId(
            targetFps = 24.0f,
            currentWidth = 1920,
            currentHeight = 1080,
            modes = samsungTvModes,
        )
        assertEquals(28, modeId)
    }

    @Test
    fun selectsExact25And2997Modes() {
        assertEquals(
            26,
            VlcDisplayFrameRate.selectBestModeId(25.0f, 1920, 1080, samsungTvModes),
        )
        assertEquals(
            24,
            VlcDisplayFrameRate.selectBestModeId(30000f / 1001f, 1920, 1080, samsungTvModes),
        )
    }

    @Test
    fun fallsBackToIntegerMultipleWhenNativeRateMissing() {
        val modes = listOf(
            ModeInfo(modeId = 1, width = 1920, height = 1080, refreshRate = 60.0f),
            ModeInfo(modeId = 2, width = 1920, height = 1080, refreshRate = 50.0f),
        )
        assertEquals(2, VlcDisplayFrameRate.selectBestModeId(25.0f, 1920, 1080, modes))
    }

    @Test
    fun fallsBackTo24When23976Absent() {
        val modes = listOf(
            ModeInfo(modeId = 1, width = 1920, height = 1080, refreshRate = 60.0f),
            ModeInfo(modeId = 2, width = 1920, height = 1080, refreshRate = 24.0f),
        )
        assertEquals(2, VlcDisplayFrameRate.selectBestModeId(23.976f, 1920, 1080, modes))
    }

    @Test
    fun ignoresDifferentResolutionModes() {
        val modes = listOf(
            ModeInfo(modeId = 29, width = 1280, height = 720, refreshRate = 23.976f),
        )
        assertNull(VlcDisplayFrameRate.selectBestModeId(23.976f, 1920, 1080, modes))
    }

    @Test
    fun ignoresInvalidFps() {
        assertNull(VlcDisplayFrameRate.selectBestModeId(0f, 1920, 1080, samsungTvModes))
        assertNull(VlcDisplayFrameRate.selectBestModeId(Float.NaN, 1920, 1080, samsungTvModes))
    }
}
