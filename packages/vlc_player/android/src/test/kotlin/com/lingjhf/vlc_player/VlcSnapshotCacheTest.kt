package com.lingjhf.vlc_player

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class VlcSnapshotCacheTest {
    @Test
    fun updatesFromEventsAndRefreshesWithoutMediaPlayer() {
        val cache = VlcSnapshotCache(initialGeneration = 1L)

        cache.onLengthChanged(120_000L, 1L)
        cache.onSeekableChanged(true, 1L)
        cache.onTimeChanged(45_000L, 1L)
        cache.onPositionChanged(0.375f, 1L)
        cache.onPlayingStateChanged(true, 1L)
        val refreshed = cache.onPropertiesRefreshed(
            expectedGeneration = 1L,
            audioDelay = 250_000L,
            subtitleDelay = -100_000L,
            audioTrack = 2,
            subtitleTrack = 4,
            videoWidth = 1920,
            videoHeight = 1080,
            videoOrientation = 0,
        )

        assertTrue(refreshed)
        val data = cache.read()
        assertEquals(1L, data.generation)
        assertEquals(120_000L, data.duration)
        assertTrue(data.isSeekable)
        assertEquals(45_000L, data.position)
        assertEquals(0.375, data.positionFraction, 1e-6)
        assertTrue(data.isPlaying)
        assertEquals(250_000L, data.audioDelay)
        assertEquals(-100_000L, data.subtitleDelay)
        assertEquals(2, data.audioTrack)
        assertEquals(4, data.subtitleTrack)
        assertEquals(1920, data.videoWidth)
        assertEquals(1080, data.videoHeight)
        assertEquals(0, data.videoOrientation)
    }

    @Test
    fun clampsNegativeTimesAndNonFinitePositions() {
        val cache = VlcSnapshotCache(initialGeneration = 1L)
        cache.onTimeChanged(-500L, 1L)
        cache.onLengthChanged(-100L, 1L)
        cache.onPositionChanged(Float.NaN, 1L)

        val data = cache.read()
        assertEquals(0L, data.position)
        assertEquals(0L, data.duration)
        assertEquals(0.0, data.positionFraction)
    }

    @Test
    fun resetOnNewGenerationClearsStateAndRejectsStaleUpdates() {
        val cache = VlcSnapshotCache(initialGeneration = 1L)
        cache.onLengthChanged(60_000L, 1L)
        cache.onSeekableChanged(true, 1L)
        cache.onTimeChanged(15_000L, 1L)
        cache.onPlayingStateChanged(true, 1L)
        cache.onPropertiesRefreshed(
            expectedGeneration = 1L,
            audioDelay = 1000L,
            subtitleDelay = 2000L,
            audioTrack = 1,
            subtitleTrack = 2,
            videoWidth = 1280,
            videoHeight = 720,
            videoOrientation = 90,
        )

        cache.reset(newGeneration = 2L)

        // Stale updates from generation 1 must be ignored.
        cache.onTimeChanged(30_000L, 1L)
        cache.onPositionChanged(0.5f, 1L)
        cache.onLengthChanged(90_000L, 1L)
        cache.onSeekableChanged(true, 1L)
        cache.onPlayingStateChanged(true, 1L)
        cache.onAudioDelayUpdated(5000L, 1L)
        cache.onSubtitleDelayUpdated(6000L, 1L)
        cache.onAudioTrackUpdated(3, 1L)
        cache.onSubtitleTrackUpdated(4, 1L)
        val staleRefresh = cache.onPropertiesRefreshed(
            expectedGeneration = 1L,
            audioDelay = 99L,
            subtitleDelay = 99L,
            audioTrack = 9,
            subtitleTrack = 9,
            videoWidth = 3840,
            videoHeight = 2160,
            videoOrientation = 0,
        )

        assertFalse(staleRefresh)
        val data = cache.read()
        assertEquals(2L, data.generation)
        assertEquals(0L, data.duration)
        assertFalse(data.isSeekable)
        assertEquals(0L, data.position)
        assertEquals(0.0, data.positionFraction)
        assertFalse(data.isPlaying)
        assertEquals(0L, data.audioDelay)
        assertEquals(0L, data.subtitleDelay)
        assertEquals(-1, data.audioTrack)
        assertEquals(-1, data.subtitleTrack)
        assertEquals(0, data.videoWidth)
        assertEquals(0, data.videoHeight)
        assertEquals(0, data.videoOrientation)
    }

    @Test
    fun concurrentReadsAndWritesRemainConsistent() {
        val cache = VlcSnapshotCache(initialGeneration = 1L)
        val pool = Executors.newFixedThreadPool(4)
        val start = CountDownLatch(1)
        val done = CountDownLatch(4)
        val errors = java.util.concurrent.ConcurrentLinkedQueue<Throwable>()

        repeat(2) { worker ->
            pool.execute {
                try {
                    start.await()
                    for (i in 1..500) {
                        cache.onTimeChanged(i.toLong() * (worker + 1), 1L)
                        cache.onPropertiesRefreshed(
                            expectedGeneration = 1L,
                            audioDelay = i.toLong(),
                            subtitleDelay = -i.toLong(),
                            audioTrack = worker + 1,
                            subtitleTrack = worker + 2,
                            videoWidth = 1920,
                            videoHeight = 1080,
                            videoOrientation = 0,
                        )
                    }
                } catch (t: Throwable) {
                    errors.add(t)
                } finally {
                    done.countDown()
                }
            }
        }
        repeat(2) {
            pool.execute {
                try {
                    start.await()
                    for (i in 1..500) {
                        val snapshot = cache.read()
                        assertEquals(1L, snapshot.generation)
                        assertTrue(snapshot.position >= 0L)
                    }
                } catch (t: Throwable) {
                    errors.add(t)
                } finally {
                    done.countDown()
                }
            }
        }

        start.countDown()
        assertTrue(done.await(10, TimeUnit.SECONDS))
        pool.shutdownNow()
        assertTrue(errors.isEmpty(), "Unexpected concurrent errors: $errors")
    }
}
