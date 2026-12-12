package com.lingjhf.vlc_player

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class VlcRetiredPlayerRegistryTest {
    @Test
    fun enforcesCapacityCapAndRefusesFurtherRetirement() {
        val registry = VlcRetiredPlayerRegistry()
        assertEquals(2, registry.maxRetired)
        assertEquals(1L, registry.currentGeneration())
        assertEquals(0, registry.retiredCount())
        assertFalse(registry.isAtCapacity())

        val first = registry.tryRetire()
        assertNotNull(first)
        assertEquals(1L, first.retiredGeneration)
        assertEquals(2L, first.newGeneration)
        assertEquals(1, registry.retiredCount())
        assertFalse(registry.isAtCapacity())

        val second = registry.tryRetire()
        assertNotNull(second)
        assertEquals(2L, second.retiredGeneration)
        assertEquals(3L, second.newGeneration)
        assertEquals(2, registry.retiredCount())
        assertTrue(registry.isAtCapacity())

        val third = registry.tryRetire()
        assertNull(third)
        assertEquals(3L, registry.currentGeneration(), "failed retire must not advance generation")
        assertEquals(2, registry.retiredCount())
        assertTrue(registry.isAtCapacity())
    }

    @Test
    fun markReleasedFreesSlotForNextRetirement() {
        val registry = VlcRetiredPlayerRegistry(maxRetired = 2)
        val first = registry.tryRetire()!!
        val second = registry.tryRetire()!!
        assertTrue(registry.isAtCapacity())

        assertTrue(registry.markReleased(first.retiredGeneration))
        assertEquals(1, registry.retiredCount())
        assertFalse(registry.isAtCapacity())
        assertFalse(registry.isRetired(first.retiredGeneration))
        assertTrue(registry.isRetired(second.retiredGeneration))

        val third = registry.tryRetire()
        assertNotNull(third)
        assertEquals(3L, third.retiredGeneration)
        assertEquals(4L, third.newGeneration)
        assertTrue(registry.isAtCapacity())
    }

    @Test
    fun duplicateAndUnknownMarkReleasedAreIdempotent() {
        val registry = VlcRetiredPlayerRegistry(maxRetired = 2)
        val first = registry.tryRetire()!!
        registry.tryRetire()!!

        assertTrue(registry.markReleased(first.retiredGeneration))
        assertFalse(registry.markReleased(first.retiredGeneration))
        assertFalse(registry.markReleased(999L))
        assertEquals(1, registry.retiredCount())
        assertFalse(registry.isAtCapacity())
    }

    @Test
    fun tracksCurrentAndRetiredGenerations() {
        val registry = VlcRetiredPlayerRegistry(maxRetired = 3)
        assertTrue(registry.isCurrentGeneration(1L))
        assertFalse(registry.isRetired(1L))

        val r1 = registry.tryRetire()!!
        assertFalse(registry.isCurrentGeneration(1L))
        assertTrue(registry.isCurrentGeneration(2L))
        assertTrue(registry.isRetired(r1.retiredGeneration))

        registry.markReleased(r1.retiredGeneration)
        assertFalse(registry.isRetired(r1.retiredGeneration))
        assertTrue(registry.isCurrentGeneration(2L))
    }
}
