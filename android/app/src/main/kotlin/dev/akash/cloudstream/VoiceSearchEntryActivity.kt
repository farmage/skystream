package dev.akash.skystream

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Minimal exported entry point allowing Android TV remote remappers
 * (e.g. tvQuickActions / Button Mapper) to trigger SkyStream Voice Discovery
 * via `dev.akash.skystream.ACTION_VOICE_SEARCH`.
 *
 * Security boundary:
 * - Accepts ONLY [ACTION_VOICE_SEARCH].
 * - Ignores all external extras, URIs, and arbitrary navigation arguments.
 * - Forwards a clean explicit internal intent to [MainActivity] and finishes
 *   immediately.
 */
class VoiceSearchEntryActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (intent?.action == ACTION_VOICE_SEARCH) {
            val forward = Intent(this, MainActivity::class.java).apply {
                action = MainActivity.INTERNAL_ACTION_START_VOICE_SEARCH
                addFlags(
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP,
                )
            }
            startActivity(forward)
        }
        finish()
    }

    companion object {
        const val ACTION_VOICE_SEARCH = "dev.akash.skystream.ACTION_VOICE_SEARCH"
    }
}