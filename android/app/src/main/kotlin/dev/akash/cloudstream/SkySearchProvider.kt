package dev.akash.skystream

import android.app.SearchManager
import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.UriMatcher
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.provider.BaseColumns
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.util.Locale

/**
 * Android TV / Google TV global search & Watch Actions ContentProvider.
 *
 * Queried by Google TV (`com.google.android.katniss` `SystemSearchableSources` /
 * `MEDIA_ON_DEVICE_LOOKUP`) when a user opens a movie/show Entity Card so Google TV
 * can surface a native "Watch with SkyStream" button even when Gemini is enabled.
 *
 * Safely extracts the query from both `selectionArgs` and `uri.lastPathSegment`
 * (avoiding the NPE bug seen in older TV search providers when `selectionArgs == null`)
 * and returns the exact columns read by Katniss `SystemSearchItem`:
 * `suggest_text_1`, `suggest_text_2`, `suggest_result_card_image`,
 * `suggest_production_year`, `suggest_duration` (ms), `suggest_video_width`,
 * `suggest_video_height`, `suggest_intent_action`, `suggest_intent_data`,
 * `suggest_intent_extra_data`.
 */
class SkySearchProvider : ContentProvider() {

    companion object {
        private const val TAG = "SkySearchProvider"
        const val PREFS_NAME = "skystream_native_config"
        const val KEY_TMDB_API_KEY = "tmdb_api_key"

        private const val AUTHORITY = "dev.akash.skystream.tvsearch"
        private const val CODE_SEARCH = 1
        private const val CODE_SEARCH_QUERY = 2

        private const val DEFAULT_LIMIT = 5
        private const val MAX_LIMIT = 10
        private const val CONNECT_TIMEOUT_MS = 3000
        private const val READ_TIMEOUT_MS = 3500
        private const val RUNTIME_TIMEOUT_MS = 2000

        private val COLUMNS = arrayOf(
            BaseColumns._ID,
            SearchManager.SUGGEST_COLUMN_TEXT_1,
            SearchManager.SUGGEST_COLUMN_TEXT_2,
            SearchManager.SUGGEST_COLUMN_RESULT_CARD_IMAGE,
            SearchManager.SUGGEST_COLUMN_PRODUCTION_YEAR,
            SearchManager.SUGGEST_COLUMN_DURATION,
            SearchManager.SUGGEST_COLUMN_VIDEO_WIDTH,
            SearchManager.SUGGEST_COLUMN_VIDEO_HEIGHT,
            SearchManager.SUGGEST_COLUMN_INTENT_ACTION,
            SearchManager.SUGGEST_COLUMN_INTENT_DATA,
            SearchManager.SUGGEST_COLUMN_INTENT_EXTRA_DATA,
        )

        private val CYRILLIC_REGEX = Regex("[\\p{InCyrillic}]")
    }

    private val uriMatcher = UriMatcher(UriMatcher.NO_MATCH).apply {
        addURI(AUTHORITY, "search", CODE_SEARCH)
        addURI(AUTHORITY, "search/*", CODE_SEARCH_QUERY)
        addURI(AUTHORITY, SearchManager.SUGGEST_URI_PATH_QUERY, CODE_SEARCH)
        addURI(AUTHORITY, "${SearchManager.SUGGEST_URI_PATH_QUERY}/*", CODE_SEARCH_QUERY)
    }

    override fun onCreate(): Boolean {
        Log.i(TAG, "onCreate initialized")
        return true
    }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor {
        val rawQuery = extractQuery(uri, selectionArgs)
        val limit = uri.getQueryParameter("limit")?.toIntOrNull()?.coerceIn(1, MAX_LIMIT)
            ?: DEFAULT_LIMIT
        Log.i(
            TAG,
            "query uri=$uri rawQuery='$rawQuery' limit=$limit match=${uriMatcher.match(uri)}",
        )

        val cursor = MatrixCursor(COLUMNS)
        if (rawQuery.isBlank()) {
            return cursor
        }

        val apiKey = resolveTmdbApiKey()
        if (apiKey.isBlank()) {
            Log.w(TAG, "TMDB API key is not configured; returning empty cursor")
            return cursor
        }

        try {
            val queryHasCyrillic = CYRILLIC_REGEX.containsMatchIn(rawQuery)
            val lang = if (queryHasCyrillic) "ru-RU" else "en-US"
            val candidates = searchTmdb(apiKey, rawQuery, lang, limit)

            val normalizedQuery = normalizeTitle(rawQuery)
            var runtimeFetches = 0

            for (item in candidates) {
                // Choose the title that best matches what Google TV queried so Katniss's
                // exact title check (iki.c) succeeds for both localized and original titles.
                val displayTitle = pickMatchingTitle(item.title, item.originalTitle, normalizedQuery)

                // Katniss Entity Watch Actions (iki.c) checks `suggest_duration` against the
                // entity's runtime window when duration matching is enabled. Fetch exact
                // runtime for the top 2 exact/close title matches.
                var durationMs = 0L
                val isCloseTitleMatch = normalizeTitle(displayTitle) == normalizedQuery ||
                    normalizeTitle(item.originalTitle) == normalizedQuery ||
                    normalizeTitle(item.title) == normalizedQuery
                if (isCloseTitleMatch && runtimeFetches < 2) {
                    durationMs = fetchRuntimeMillis(apiKey, item.mediaType, item.id)
                    runtimeFetches++
                }

                val deepLink = "skystream://tmdb/${item.mediaType}/${item.id}"
                cursor.addRow(
                    arrayOf<Any?>(
                        item.id.toLong(),
                        displayTitle,
                        item.overview.take(160),
                        item.posterUrl,
                        item.year,
                        durationMs,
                        1920,
                        1080,
                        "android.intent.action.VIEW",
                        deepLink,
                        "${item.mediaType}:${item.id}",
                    ),
                )
            }
            Log.i(TAG, "query '$rawQuery' -> returned ${cursor.count} rows")
        } catch (e: Exception) {
            Log.e(TAG, "query '$rawQuery' failed: ${e.message}", e)
        }

        return cursor
    }

    private fun extractQuery(uri: Uri, selectionArgs: Array<out String>?): String {
        val fromArgs = selectionArgs?.firstOrNull()?.trim()
        if (!fromArgs.isNullOrEmpty()) return fromArgs

        val fromParam = uri.getQueryParameter("query")?.trim()
        if (!fromParam.isNullOrEmpty()) return fromParam

        val last = uri.lastPathSegment?.trim()
        if (!last.isNullOrEmpty() &&
            last != "search" &&
            last != SearchManager.SUGGEST_URI_PATH_QUERY
        ) {
            return last
        }
        return ""
    }

    private fun resolveTmdbApiKey(): String {
        val ctx = context ?: return BuildConfig.TMDB_API_KEY
        val saved = ctx.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_TMDB_API_KEY, null)
            ?.trim()
        if (!saved.isNullOrEmpty()) return saved
        return BuildConfig.TMDB_API_KEY
    }

    private data class TmdbHit(
        val id: Int,
        val mediaType: String,
        val title: String,
        val originalTitle: String,
        val year: Int,
        val overview: String,
        val posterUrl: String,
    )

    private fun searchTmdb(apiKey: String, query: String, language: String, limit: Int): List<TmdbHit> {
        val encoded = URLEncoder.encode(query, "UTF-8")
        val urlStr =
            "https://api.themoviedb.org/3/search/multi?api_key=$apiKey&language=$language&query=$encoded&include_adult=false&page=1"
        val json = httpGetJson(urlStr, CONNECT_TIMEOUT_MS, READ_TIMEOUT_MS) ?: return emptyList()
        val results = json.optJSONArray("results") ?: JSONArray()
        val out = mutableListOf<TmdbHit>()

        for (i in 0 until results.length()) {
            if (out.size >= limit) break
            val obj = results.optJSONObject(i) ?: continue
            val mediaType = obj.optString("media_type")
            if (mediaType != "movie" && mediaType != "tv") continue

            val id = obj.optInt("id", -1)
            if (id <= 0) continue

            val title = if (mediaType == "movie") {
                obj.optString("title").ifBlank { obj.optString("original_title") }
            } else {
                obj.optString("name").ifBlank { obj.optString("original_name") }
            }
            val originalTitle = if (mediaType == "movie") {
                obj.optString("original_title").ifBlank { title }
            } else {
                obj.optString("original_name").ifBlank { title }
            }
            if (title.isBlank()) continue

            val dateStr = if (mediaType == "movie") {
                obj.optString("release_date")
            } else {
                obj.optString("first_air_date")
            }
            val year = if (dateStr.length >= 4) dateStr.substring(0, 4).toIntOrNull() ?: 0 else 0
            val posterPath = obj.optString("poster_path")
            val posterUrl = if (posterPath.isNotBlank() && posterPath != "null") {
                "https://image.tmdb.org/t/p/w500$posterPath"
            } else {
                ""
            }
            val overview = obj.optString("overview")

            out.add(
                TmdbHit(
                    id = id,
                    mediaType = mediaType,
                    title = title,
                    originalTitle = originalTitle,
                    year = year,
                    overview = overview,
                    posterUrl = posterUrl,
                ),
            )
        }
        return out
    }

    private fun fetchRuntimeMillis(apiKey: String, mediaType: String, id: Int): Long {
        return try {
            val endpoint = if (mediaType == "tv") "tv" else "movie"
            val urlStr = "https://api.themoviedb.org/3/$endpoint/$id?api_key=$apiKey"
            val json = httpGetJson(urlStr, RUNTIME_TIMEOUT_MS, RUNTIME_TIMEOUT_MS) ?: return 0L
            val minutes = if (mediaType == "movie") {
                json.optInt("runtime", 0)
            } else {
                val arr = json.optJSONArray("episode_run_time")
                if (arr != null && arr.length() > 0) arr.optInt(0, 0) else 0
            }
            if (minutes > 0) minutes.toLong() * 60_000L else 0L
        } catch (e: Exception) {
            Log.w(TAG, "runtime fetch failed for $mediaType/$id: ${e.message}")
            0L
        }
    }

    private fun httpGetJson(urlStr: String, connectTimeoutMs: Int, readTimeoutMs: Int): JSONObject? {
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = connectTimeoutMs
                readTimeout = readTimeoutMs
                setRequestProperty("Accept", "application/json")
            }
            if (conn.responseCode != HttpURLConnection.HTTP_OK) {
                Log.w(TAG, "HTTP ${conn.responseCode} from TMDB")
                return null
            }
            val body = BufferedReader(InputStreamReader(conn.inputStream, Charsets.UTF_8)).use {
                it.readText()
            }
            JSONObject(body)
        } finally {
            conn?.disconnect()
        }
    }

    private fun pickMatchingTitle(title: String, originalTitle: String, normalizedQuery: String): String {
        if (normalizeTitle(title) == normalizedQuery) return title
        if (normalizeTitle(originalTitle) == normalizedQuery) return originalTitle
        return title
    }

    private fun normalizeTitle(value: String): String {
        return value.trim().lowercase(Locale.ROOT).replace(Regex("\\s+"), " ")
    }

    override fun getType(uri: Uri): String = SearchManager.SUGGEST_MIME_TYPE

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = 0
}