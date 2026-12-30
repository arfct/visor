package com.artifact.visor.core

/**
 * The sounds done and input notifications play. A theme has two files in App/Sounds,
 * `<theme>-done.wav` and `<theme>-input.wav`, the input one louder; [system] is the system's
 * notification sound for both. The Mac and iPhone apps have the same themes.
 */
enum class NoticeSound(val title: String) {
    paper("Paper"), pencil("Pencil"), glitch("Glitch"), chime("Chime"), system("System");

    val rawValue: String get() = name

    /** The file a notification of [change] plays; null for the system's sound. */
    fun file(change: ChatNotice.Change): String? = if (this == system) null else "$rawValue-${change.rawValue}.wav"

    companion object {
        val standard = paper
        fun fromRawValue(s: String): NoticeSound? = entries.firstOrNull { it.rawValue == s }
    }
}
