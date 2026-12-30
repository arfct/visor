package com.artifact.visor

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import com.artifact.visor.core.ActivityItem
import com.artifact.visor.core.BoardSummary
import com.artifact.visor.core.ChatNotice
import com.artifact.visor.core.NoticeSound
import com.artifact.visor.core.PhoneLink
import com.artifact.visor.core.RowText

/** The notifications Visor posts while it is open. Main thread only. */
class Notices(private val context: Context) {
    enum class Kind(val title: String, val standard: Boolean, val icon: Int) {
        input("Needs me", true, R.drawable.ic_sms),
        done("Finishes", true, R.drawable.ic_check),
        failed("Fails", false, R.drawable.ic_close);

        val key: String get() = "notify.$name"

        /** A failure needs a person, so it sounds like input. */
        val change: ChatNotice.Change get() = if (this == done) ChatNotice.Change.done else ChatNotice.Change.input
    }

    private val manager = context.getSystemService(NotificationManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var playing = emptyList<Ringtone>()

    /** Whether the person lets Visor post at all. */
    val allowed: Boolean
        get() = context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED &&
            manager.areNotificationsEnabled()

    private val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION)
        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()

    /** By name, not by number: a channel keeps its address across updates, which renumber resources. */
    private fun uri(sound: NoticeSound, change: ChatNotice.Change): Uri =
        sound.file(change)?.let { Uri.parse("android.resource://${context.packageName}/raw/${resource(it)}") }
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)

    /**
     * One channel for each kind. A channel's sound can't change once it exists, so a new theme takes
     * new channels, with the importance the person gave the ones they replace. An id is never used
     * twice: Android gives a deleted channel's old settings back to the next one with its id.
     */
    fun openChannels() {
        val sound = Prefs.sound
        val old = manager.notificationChannels
        if (Kind.entries.all { k -> old.any { it.id == channel(k) && it.sound == uri(sound, k.change) } }) return
        val before = Kind.entries.associateWith(::channel)
        Prefs.channels++
        for (k in Kind.entries) {
            val id = channel(k)
            val was = old.firstOrNull { it.id == before[k] }
            manager.createNotificationChannel(
                NotificationChannel(id, k.title, was?.importance ?: NotificationManager.IMPORTANCE_HIGH)
                    .apply { setSound(uri(sound, k.change), attributes) },
            )
        }
        val keep = Kind.entries.map(::channel)
        old.filter { it.id !in keep }.forEach { manager.deleteNotificationChannel(it.id) }
    }

    fun post(item: ActivityItem, kind: Kind, line: String) {
        if (!allowed) return
        // The item's address goes along, for a tap that starts the app before the board has loaded.
        val open = Intent(Intent.ACTION_VIEW, PhoneLink.item(item.key)?.let(Uri::parse), context, MainActivity::class.java)
        if (!item.isPrivate) open.putExtra(MainActivity.url, item.url).putExtra(MainActivity.web, item.webURL)
        val n = Notification.Builder(context, channel(kind))
            .setSmallIcon(kind.icon)
            .setContentTitle(if (item.isPrivate) RowText.privateTitle else item.title)
            .setContentText(if (item.isPrivate) BoardSummary.line(item) ?: line else line)
            .setContentIntent(PendingIntent.getActivity(context, 0, open, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            .setAutoCancel(true)
            .build()
        manager.notify(item.key, 0, n)
    }

    /** Plays done, then input a second later, for choosing a theme. The system's one sound plays once. */
    fun preview(sound: NoticeSound) {
        main.removeCallbacksAndMessages(null)
        playing.forEach { it.stop() }
        playing = ChatNotice.Change.entries.map { uri(sound, it) }.distinct().mapNotNull { u ->
            RingtoneManager.getRingtone(context, u)?.apply { audioAttributes = attributes }
        }
        playing.forEachIndexed { n, r -> main.postDelayed({ r.play() }, n * 1000L) }
    }

    companion object {
        fun enabled(k: Kind): Boolean = Prefs.defaults.getBoolean(k.key, k.standard)
        fun enable(k: Kind, on: Boolean) = Prefs.defaults.edit().putBoolean(k.key, on).apply()

        private fun channel(k: Kind): String = "${k.name}-${Prefs.channels}"

        /** The raw resource app/build.gradle.kts makes of a file in App/Sounds. */
        internal fun resource(file: String): String = file.removeSuffix(".wav").replace('-', '_')
    }
}
