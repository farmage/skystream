package dev.akash.skystream.voice

data class SpeechRecognitionConfig(
    val languageTag: String? = null,
    val preferOffline: Boolean = false,
    val partialResults: Boolean = true,
    val maxResults: Int = 3,
)