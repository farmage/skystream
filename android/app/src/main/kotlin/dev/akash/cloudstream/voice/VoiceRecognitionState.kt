package dev.akash.skystream.voice

enum class VoiceRecognitionState(val wireValue: String) {
    IDLE("idle"),
    PERMISSION_REQUESTING("permission_requesting"),
    CONNECTING("connecting"),
    STARTING("starting"),
    LISTENING("listening"),
    PROCESSING("processing"),
    ERROR("error"),
    CANCELLED("cancelled"),
}