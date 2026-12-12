package com.lingjhf.vlc_player

/**
 * Thread-safe cache of libVLC player properties read by [VlcPlayerPlatformView.sendSnapshot].
 *
 * Keeps the Android main thread free of synchronous libVLC JNI calls (which
 * acquire libVLC's input lock and can ANR when a stream read stalls). Updated
 * from `MediaPlayer.Event` payloads on the main thread and from background
 * refreshes on the view's serial command executor, guarded by [generation] so
 * stale updates from a retired player never clobber the active player's state.
 */
internal class VlcSnapshotCache(initialGeneration: Long = 1L) {
    data class Data(
        val generation: Long = 1L,
        val duration: Long = 0L,
        val isSeekable: Boolean = false,
        val position: Long = 0L,
        val positionFraction: Double = 0.0,
        val audioDelay: Long = 0L,
        val subtitleDelay: Long = 0L,
        val audioTrack: Int = -1,
        val subtitleTrack: Int = -1,
        val videoWidth: Int = 0,
        val videoHeight: Int = 0,
        val videoOrientation: Int = 0,
        val isPlaying: Boolean = false,
    )

    private val lock = Any()
    private var generation: Long = initialGeneration
    private var duration: Long = 0L
    private var isSeekable: Boolean = false
    private var position: Long = 0L
    private var positionFraction: Double = 0.0
    private var audioDelay: Long = 0L
    private var subtitleDelay: Long = 0L
    private var audioTrack: Int = -1
    private var subtitleTrack: Int = -1
    private var videoWidth: Int = 0
    private var videoHeight: Int = 0
    private var videoOrientation: Int = 0
    private var isPlaying: Boolean = false

    fun read(): Data = synchronized(lock) {
        Data(
            generation = generation,
            duration = duration,
            isSeekable = isSeekable,
            position = position,
            positionFraction = positionFraction,
            audioDelay = audioDelay,
            subtitleDelay = subtitleDelay,
            audioTrack = audioTrack,
            subtitleTrack = subtitleTrack,
            videoWidth = videoWidth,
            videoHeight = videoHeight,
            videoOrientation = videoOrientation,
            isPlaying = isPlaying,
        )
    }

    fun currentGeneration(): Long = synchronized(lock) { generation }

    fun reset(newGeneration: Long) = synchronized(lock) {
        generation = newGeneration
        duration = 0L
        isSeekable = false
        position = 0L
        positionFraction = 0.0
        audioDelay = 0L
        subtitleDelay = 0L
        audioTrack = -1
        subtitleTrack = -1
        videoWidth = 0
        videoHeight = 0
        videoOrientation = 0
        isPlaying = false
    }

    fun onTimeChanged(timeMs: Long, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        position = timeMs.coerceAtLeast(0L)
    }

    fun onPositionChanged(fraction: Float, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        positionFraction = if (fraction.isFinite()) fraction.toDouble() else 0.0
    }

    fun onLengthChanged(lengthMs: Long, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        duration = lengthMs.coerceAtLeast(0L)
    }

    fun onSeekableChanged(seekable: Boolean, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        isSeekable = seekable
    }

    fun onPlayingStateChanged(playing: Boolean, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        isPlaying = playing
    }

    fun onSeekTimeOptimistic(timeMs: Long, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        position = timeMs.coerceAtLeast(0L)
    }

    fun onSeekFractionOptimistic(fraction: Float, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        positionFraction = if (fraction.isFinite()) fraction.toDouble() else 0.0
    }

    fun onAudioDelayUpdated(delayUs: Long, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        audioDelay = delayUs
    }

    fun onSubtitleDelayUpdated(delayUs: Long, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        subtitleDelay = delayUs
    }

    fun onAudioTrackUpdated(trackId: Int, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        audioTrack = trackId
    }

    fun onSubtitleTrackUpdated(trackId: Int, expectedGeneration: Long = currentGeneration()) = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized
        subtitleTrack = trackId
    }

    fun onPropertiesRefreshed(
        expectedGeneration: Long,
        audioDelay: Long,
        subtitleDelay: Long,
        audioTrack: Int,
        subtitleTrack: Int,
        videoWidth: Int,
        videoHeight: Int,
        videoOrientation: Int,
    ): Boolean = synchronized(lock) {
        if (generation != expectedGeneration) return@synchronized false
        this.audioDelay = audioDelay
        this.subtitleDelay = subtitleDelay
        this.audioTrack = audioTrack
        this.subtitleTrack = subtitleTrack
        if (videoWidth > 0 && videoHeight > 0) {
            this.videoWidth = videoWidth
            this.videoHeight = videoHeight
            this.videoOrientation = videoOrientation
        }
        true
    }
}
