package com.lingjhf.vlc_player

/**
 * Bounded lifecycle tracker for retired libVLC [org.videolan.libvlc.MediaPlayer]
 * instances currently stopping/releasing on background threads.
 *
 * Caps concurrent retired players at [maxRetired] so stalled network reads
 * cannot cause unbounded allocations of `MediaPlayer`, `VLCVideoLayout`,
 * `SurfaceTexture`, or MediaCodec decoder slots.
 */
internal class VlcRetiredPlayerRegistry(
    val maxRetired: Int = DEFAULT_MAX_RETIRED,
) {
    data class Retirement(
        val retiredGeneration: Long,
        val newGeneration: Long,
    )

    init {
        require(maxRetired > 0) { "maxRetired must be positive, was $maxRetired" }
    }

    private val lock = Any()
    private var generation: Long = 1L
    private val retiredGenerations = LinkedHashSet<Long>()

    fun currentGeneration(): Long = synchronized(lock) { generation }

    fun retiredCount(): Int = synchronized(lock) { retiredGenerations.size }

    fun isAtCapacity(): Boolean = synchronized(lock) { retiredGenerations.size >= maxRetired }

    fun isCurrentGeneration(gen: Long): Boolean = synchronized(lock) { generation == gen }

    fun isRetired(gen: Long): Boolean = synchronized(lock) { retiredGenerations.contains(gen) }

    /**
     * Attempts to retire the current generation and advance to a new one.
     * Returns `null` without advancing if [maxRetired] retired players are
     * already awaiting release.
     */
    fun tryRetire(): Retirement? = synchronized(lock) {
        if (retiredGenerations.size >= maxRetired) {
            return@synchronized null
        }
        val retiredGen = generation
        retiredGenerations.add(retiredGen)
        generation += 1L
        Retirement(retiredGeneration = retiredGen, newGeneration = generation)
    }

    /**
     * Marks [retiredGeneration] as fully released, freeing its slot.
     * Idempotent: duplicate calls for the same generation return `false` and
     * do not alter the count.
     */
    fun markReleased(retiredGeneration: Long): Boolean = synchronized(lock) {
        retiredGenerations.remove(retiredGeneration)
    }

    companion object {
        const val DEFAULT_MAX_RETIRED = 2
    }
}
