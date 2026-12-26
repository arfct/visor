package com.artifact.visor

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.artifact.visor.core.ActivityDirectory
import com.artifact.visor.core.ActivityFilter
import com.artifact.visor.core.ActivityItem
import com.artifact.visor.core.ActivitySource
import com.artifact.visor.core.ActivityStore
import com.artifact.visor.core.AddLink
import com.artifact.visor.core.BoardSummary
import com.artifact.visor.core.PhoneLink
import com.artifact.visor.core.SourceStatus
import com.artifact.visor.core.currentDate
import com.artifact.visor.core.timeIntervalSince
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.time.Instant
import kotlin.time.Duration.Companion.seconds

/**
 * The board on screen: one activity server's items, filtered and sorted, and the copy kept for the
 * widget. Main thread only.
 */
class BoardModel(private val context: Context) {
    var items by mutableStateOf(emptyList<ActivityItem>())
        private set
    var summary by mutableStateOf(BoardSummary())
        private set
    var directory by mutableStateOf(ActivityDirectory())
        private set
    /** The people the server's items can be shown for. */
    var users by mutableStateOf(emptyList<ActivityFilter.Person>())
        private set
    /** Whether the board asks whose items to show: once per server, when it has two or more people's. */
    var asking by mutableStateOf(false)
        private set
    var status by mutableStateOf(SourceStatus(id = "server"))
        private set
    /** The address in use; follows [Prefs.server]. */
    var server by mutableStateOf(Prefs.server)
        private set
    /** Private items whose words the person has asked to see, until the app closes. */
    var revealed by mutableStateOf(emptySet<String>())
        private set
    /** What a `visor://add` link asks for, until the person answers. */
    var proposal by mutableStateOf<AddLink.Proposal?>(null)
    var linkError by mutableStateOf<String?>(null)
    /** Sample items and no network. Set before [start], in debug builds only. */
    var demo by mutableStateOf(false)
    /** With [demo], asks whose items to show, as if for the first time. */
    var demoAsks = false

    val store = ActivityStore(origin = "phone")
    private var source: ActivitySource? = null
    private val scope = MainScope()
    private var savedAt = Instant.EPOCH
    private var saveLater: Job? = null

    init {
        store.restoreCleared(Prefs.cleared)
        store.onCleared = { Prefs.cleared = it }
        store.observe(context.mainExecutor) { changed() }
    }

    // Connection

    fun start() {
        if (demo) {
            if (items.isEmpty()) {
                if (demoAsks) { Prefs.person = null; Prefs.personAsked = false }
                Demo.seed(store)
            }
            return
        }
        if (source != null) return
        val s = ActivitySource(Prefs.source(), store, session)
        if (s == null) {
            store.setStatus(SourceStatus("server", SourceStatus.Health.unavailable, "not a web address"))
            return
        }
        source = s
        s.start()
    }

    /** The activity is out of sight: close the stream, so it reconnects at once on return. */
    fun pause() {
        source?.stop()
        source = null
        save()
    }

    /** Connects again, for a permission that has just been given. */
    fun reconnect() {
        pause()
        start()
    }

    /** Switches to another server. */
    fun use(server: String) {
        pause()
        store.removePath("remote:server")
        store.setStatus(SourceStatus(id = "server"))
        Prefs.server = server
        Prefs.person = null
        Prefs.personAsked = false
        this.server = server
        start()
    }

    /** Shows only this person's items, or everyone's for null, and doesn't ask again. */
    fun choose(person: String?) {
        Prefs.person = person
        Prefs.personAsked = true
        changed()
    }

    // Changes

    /** Reads the store again; also called when a filter setting changes. */
    fun changed() {
        val all = store.visible(sort = Prefs.sort)
        directory = store.directory()
        users = ActivityFilter.users(all, directory)
        asking = users.size > 1 && Prefs.person == null && !Prefs.personAsked && (!demo || demoAsks)
        items = Prefs.filter.apply(all)
        summary = BoardSummary(items)
        store.status("server")?.let { status = it }
        if (status.lastOK != null || demo) saveSoon()
    }

    val serverName: String
        get() = items.firstOrNull { it.origin.isNotEmpty() && it.via == null }?.let { store.originName(it.origin) } ?: Prefs.serverHost

    // The widget's copy

    /** At most every 20 seconds while the app is open. */
    private fun saveSoon() {
        if (saveLater != null) return
        val wait = maxOf(1.0, 20 - currentDate().timeIntervalSince(savedAt))
        saveLater = scope.launch {
            delay(wait.seconds)
            save()
        }
    }

    private fun save() {
        saveLater?.cancel()
        saveLater = null
        if (status.lastOK == null && !demo) return
        savedAt = currentDate()
        val board = Board(items, directory, demo = demo)
        if (Prefs.board?.copy(at = board.at) != board) Prefs.board = board
    }

    // Opening

    fun tap(item: ActivityItem) {
        if (item.isPrivate && item.key !in revealed) {
            revealed = revealed + item.key
            return
        }
        store.markRead(item)
        open(item.url, item.webURL)
    }

    /** Opens the item in its own app, or its web page when no app takes it. */
    fun open(url: String?, web: String? = null) {
        PhoneLink.candidates(url, web).any(::launch)
    }

    private fun launch(c: PhoneLink.Candidate): Boolean {
        // Browsable, so a board's address reaches only what a web page's link could.
        val i = Intent(Intent.ACTION_VIEW, Uri.parse(c.url)).addCategory(Intent.CATEGORY_BROWSABLE).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (c.appOnly) i.addFlags(Intent.FLAG_ACTIVITY_REQUIRE_NON_BROWSER)
        return start(i)
    }

    private fun start(i: Intent): Boolean = try {
        context.startActivity(i)
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: SecurityException) {
        false
    }

    fun openTailscale() {
        val app = context.packageManager.getLaunchIntentForPackage(tailscale)
        if (app == null || !start(app)) open("https://play.google.com/store/apps/details?id=$tailscale")
    }

    /** A tap on a widget row. The widget's own copy has the address when the app has just started. */
    private fun openItem(key: String) {
        val i = items.firstOrNull { it.key == key }
        if (i == null) {
            Prefs.board?.rows?.firstOrNull { it.id == key }?.let { open(it.url, it.web) }
        } else if (!i.isPrivate) {
            store.markRead(i)
            open(i.url, i.webURL)
        }
    }

    /** Answers a `visor://` link. */
    fun openLink(link: String) {
        PhoneLink.itemKey(link)?.let { return openItem(it) }
        try {
            val a = AddLink.parse(link, listOf(Prefs.source()))
            if (a is AddLink.Action.add) {
                if (a.proposal.source.kind == "activity") proposal = a.proposal
                else linkError = "Visor for Android reads activity servers only."
            }
        } catch (e: AddLink.Failure) {
            linkError = e.description
        }
    }

    companion object {
        lateinit var shared: BoardModel
        private const val tailscale = "com.tailscale.ipn"
        private val session by lazy { Net.guarded(ActivitySource.defaultSession.newBuilder()).build() }
    }
}
