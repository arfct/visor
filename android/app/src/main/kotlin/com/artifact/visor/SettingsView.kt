package com.artifact.visor

import android.content.Intent
import android.graphics.Paint
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.union
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.artifact.revision.Revision
import com.artifact.visor.core.ActivityFilter
import com.artifact.visor.core.ActivitySort
import com.artifact.visor.core.Euclid
import com.artifact.visor.core.NoticeSound
import com.artifact.visor.core.SourceStatus
import com.artifact.visor.core.StateLook
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

private val card = Euclid.color(Euclid.Hue.neutral, 950)

@Composable
fun SettingsView(model: BoardModel, done: () -> Unit) {
    var person by remember(model.server) { mutableStateOf(Prefs.person) }
    var sort by remember { mutableStateOf(Prefs.sort) }
    var background by remember { mutableStateOf(Prefs.showBackground) }
    var ci by remember { mutableStateOf(Prefs.showCI) }
    var server by rememberSaveable(model.server) { mutableStateOf(model.server) }
    var sound by remember { mutableStateOf(Prefs.sound) }
    val focus = LocalFocusManager.current
    val context = LocalContext.current
    fun connect() {
        val a = address(server) ?: return
        focus.clearFocus()
        server = a
        if (a != Prefs.server) model.use(a)
    }
    BackHandler(onBack = done)
    Column(
        Modifier.fillMaxSize().background(Color.Black)
            // Takes the touches the board behind it would get.
            .clickable(remember { MutableInteractionSource() }, indication = null) { focus.clearFocus() }
            .windowInsetsPadding(WindowInsets.displayCutout.union(WindowInsets.ime))
            .verticalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        Row(Modifier.fillMaxWidth().padding(start = 4.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Text("Settings", Modifier.semantics { heading() }, color = Ink.strong, fontSize = 22.sp, fontWeight = FontWeight.SemiBold)
            Action("Done", onClick = done)
        }
        Section("Show") {
            Picker("Sort by", sort.title, ActivitySort.allCases, { it.title }) { sort = it; Prefs.sort = it; model.changed() }
            Line()
            Toggle("Background tasks", background) { background = it; Prefs.showBackground = it; model.changed() }
            Line()
            Toggle("CI runs", ci) { ci = it; Prefs.showCI = it; model.changed() }
        }
        Section("Notify when a chat", "Notifications arrive only while Visor is open.") {
            if (!model.notifyAllowed) {
                Action("Allow notifications in Settings") {
                    context.startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName))
                }
                Line()
            }
            Notices.Kind.entries.forEach { k ->
                var on by remember { mutableStateOf(Notices.enabled(k)) }
                Toggle(k.title, on) { on = it; Notices.enable(k, it) }
                Line()
            }
            Picker("Sound", sound.title, NoticeSound.entries, { it.title }) {
                sound = it; Prefs.sound = it
                model.notices.openChannels()
                model.notices.preview(it)
            }
        }
        Section("Server", serverNote(model)) {
            BasicTextField(
                server, { server = it },
                Modifier.fillMaxWidth().padding(16.dp).semantics { contentDescription = "Address" },
                textStyle = TextStyle(color = Ink.text, fontSize = 17.sp), singleLine = true, cursorBrush = SolidColor(Ink.text),
                keyboardOptions = KeyboardOptions(KeyboardCapitalization.None, autoCorrectEnabled = false, KeyboardType.Uri, ImeAction.Go),
                keyboardActions = KeyboardActions(onGo = { connect() }),
            )
            if (server != model.server) {
                Line()
                Action("Connect", enabled = address(server) != null, onClick = ::connect)
            }
            Line()
            val choices = listOf(null) + choices(model, person)
            Picker("Show items for", choices.firstOrNull { it?.id == person }?.name ?: "Everyone", choices, { it?.name ?: "Everyone" }) {
                person = it?.id; model.choose(it?.id)
            }
        }
        Section("Feedback", "You can also take a screenshot or shake the phone. The picture shows what is on screen, so check it before you send.") {
            Action("Send feedback", onClick = Revision::present)
        }
    }
}

/** The people who have items now, and the chosen one when none of theirs is listed. */
private fun choices(model: BoardModel, person: String?): List<ActivityFilter.Person> {
    if (person == null || model.users.any { it.id == person }) return model.users
    return model.users + ActivityFilter.Person(person, model.directory.people[person]?.name ?: person)
}

/** The address as it is stored, or null when it isn't a web address. */
internal fun address(typed: String): String? = typed.trim().takeIf { it.toHttpUrlOrNull() != null }?.removeSuffix("/")

private fun serverNote(model: BoardModel): String = when {
    model.demo -> "Demo items. Nothing is fetched."
    model.status.health == SourceStatus.Health.ok -> "Connected."
    model.status.health == SourceStatus.Health.unavailable -> "Not answering: ${model.status.message ?: "unknown"}."
    else -> "Connecting."
}

@Composable
private fun Section(title: String, note: String? = null, rows: @Composable ColumnScope.() -> Unit) {
    Text(title, Modifier.padding(start = 16.dp, top = 24.dp, bottom = 8.dp).semantics { heading() }, color = Ink.dim, fontSize = 15.sp)
    Column(Modifier.clip(RoundedCornerShape(20.dp)).background(card.color), content = rows)
    if (note != null) Text(note, Modifier.padding(start = 16.dp, top = 8.dp, end = 16.dp), color = Ink.dim, fontSize = 13.sp, lineHeight = 18.sp)
}

@Composable
private fun Line() = Spacer(Modifier.padding(start = 16.dp).fillMaxWidth().height(1.dp).background(Euclid.color(Euclid.Hue.neutral, 850).color))

@Composable
private fun Setting(label: String, modifier: Modifier, value: @Composable () -> Unit) =
    Row(modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 16.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f), color = Ink.text, fontSize = 17.sp)
        value()
    }

@Composable
private fun <T> Picker(label: String, value: String, choices: List<T>, name: (T) -> String, pick: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Setting(label, Modifier.clickable(role = Role.DropdownList) { open = true }) {
        Box {
            Text(value, color = Ink.dim, fontSize = 17.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            DropdownMenu(open, { open = false }) {
                choices.forEach { c -> DropdownMenuItem({ Text(name(c)) }, { open = false; pick(c) }) }
            }
        }
    }
}

@Composable
private fun Toggle(label: String, on: Boolean, set: (Boolean) -> Unit) {
    val at by animateFloatAsState(if (on) 1f else 0f, label = "switch")
    Setting(label, Modifier.toggleable(on, role = Role.Switch, onValueChange = set)) {
        Spacer(Modifier.size(50.dp, 30.dp).drawBehind {
            val r = size.height / 2
            val paint = Paint(Paint.ANTI_ALIAS_FLAG)
            paint.setColor((if (on) StateLook.Tone.green.led else Euclid.color(Euclid.Hue.neutral, 700)).pack())
            drawIntoCanvas {
                it.nativeCanvas.drawRoundRect(0f, 0f, size.width, size.height, r, r, paint)
                paint.color = android.graphics.Color.WHITE
                it.nativeCanvas.drawCircle(r + (size.width - 2 * r) * at, r, r - 2.dp.toPx(), paint)
            }
        })
    }
}

@Composable
private fun Action(label: String, enabled: Boolean = true, onClick: () -> Unit) =
    Box(Modifier.clickable(enabled, role = Role.Button, onClick = onClick).heightIn(min = 48.dp).padding(horizontal = 16.dp), Alignment.CenterStart) {
        ToneText(label, if (enabled) StateLook.Tone.green.text else Ink.dimP3, 17.sp)
    }
