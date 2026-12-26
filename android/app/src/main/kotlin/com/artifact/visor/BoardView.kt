package com.artifact.visor

import android.content.Context
import android.content.Intent
import android.graphics.Paint
import android.text.format.DateFormat
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.displayCutout
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.SwipeToDismissBox
import androidx.compose.material3.SwipeToDismissBoxValue
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberSwipeToDismissBoxState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.State
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.artifact.visor.core.ActivityDirectory
import com.artifact.visor.core.ActivityFilter
import com.artifact.visor.core.ActivityItem
import com.artifact.revision.Revision
import com.artifact.visor.core.ActivityStore
import com.artifact.visor.core.Euclid
import com.artifact.visor.core.RowText
import com.artifact.visor.core.SourceStatus
import com.artifact.visor.core.StateLook
import com.artifact.visor.core.currentDate
import com.artifact.visor.core.timeIntervalSince
import kotlinx.coroutines.delay
import java.time.Instant
import java.util.Date
import kotlin.time.Duration.Companion.seconds

@Composable
fun BoardView(model: BoardModel) {
    var settings by rememberSaveable { mutableStateOf(false) }
    SideEffect { Revision.route = { if (settings) "/settings" else "/board" } }
    val still = rememberStill()
    val clock = rememberWallClock(running = !still && model.items.any { StateLook(it).led.isLit })
    Box(Modifier.fillMaxSize().background(Color.Black)) {
        Board(model, clock, still) { settings = true }
        LightStrip(
            model.items, clock, still,
            Modifier.windowInsetsPadding(WindowInsets.displayCutout.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
                .fillMaxWidth().height(150.dp),
        )
        AnimatedVisibility(settings, enter = slideInVertically { it }, exit = slideOutVertically { it }) {
            SettingsView(model) { settings = false }
        }
    }
    model.proposal?.let { p ->
        AlertDialog(
            onDismissRequest = { model.proposal = null },
            title = { Text("Use this server?") },
            text = { Text("${p.source.url}\nIt replaces ${Prefs.serverHost}.") },
            confirmButton = { TextButton({ model.proposal = null; model.use(p.source.url) }) { Text("Use ${p.name}") } },
            dismissButton = { TextButton({ model.proposal = null }) { Text("Cancel") } },
        )
    }
    model.linkError?.let { e ->
        AlertDialog(
            onDismissRequest = { model.linkError = null },
            title = { Text("The link didn't work") },
            text = { Text(e) },
            confirmButton = { TextButton({ model.linkError = null }) { Text("OK") } },
        )
    }
}

@Composable
private fun Board(model: BoardModel, clock: State<Double>, still: Boolean, openSettings: () -> Unit) {
    val now by produceState(currentDate(), model.items) {
        while (true) {
            value = currentDate()
            delay(30.seconds)
        }
    }
    val cutout = WindowInsets.displayCutout.asPaddingValues()
    val dir = LocalLayoutDirection.current
    val sides = Modifier.padding(start = cutout.calculateStartPadding(dir) + 20.dp, end = cutout.calculateEndPadding(dir) + 16.dp)
    LazyColumn(
        Modifier.fillMaxSize(),
        contentPadding = PaddingValues(top = cutout.calculateTopPadding() + 30.dp, bottom = cutout.calculateBottomPadding() + 40.dp),
    ) {
        item { Header(model, openSettings, sides.padding(bottom = 10.dp)) }
        if (model.asking) item { PersonPrompt(model.users, model::choose, sides.padding(bottom = 10.dp)) }
        if (model.items.isEmpty()) item { Empty(model, sides.padding(top = 20.dp)) }
        items(model.items, key = { it.key }) { item ->
            Box(Modifier.animateItem()) {
                // A failure that comes back after it was cleared is a new row to swipe.
                key(item.stateSince) {
                    Clearable(item, { model.store.clearError(item) }) { PressRow(model, item, now, clock, still, sides) }
                }
            }
        }
    }
}

private val BoardModel.reachable: Boolean get() = demo || status.health != SourceStatus.Health.unavailable

private fun subtitle(model: BoardModel, context: Context): String {
    val last = model.status.lastOK
    if (!model.reachable) {
        val heard = last?.let { ". Last heard ${DateFormat.getTimeFormat(context).format(Date.from(it))}" } ?: ""
        return "Can't reach ${Prefs.serverHost}$heard"
    }
    if (last == null && !model.demo) return "Connecting to ${Prefs.serverHost}"
    return listOfNotNull(
        if (model.summary.needs > 0) "${model.summary.working} working" else null,
        Prefs.person?.let { model.directory.people[it]?.name ?: it },
        model.serverName,
    ).joinToString(" · ")
}

@Composable
private fun Header(model: BoardModel, openSettings: () -> Unit, modifier: Modifier) {
    Row(modifier) {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(
                if (model.status.lastOK == null && !model.demo) "Visor" else model.summary.headline,
                Modifier.semantics { heading() }, color = Ink.strong, fontSize = 34.sp, fontWeight = FontWeight.SemiBold,
            )
            ToneText(subtitle(model, LocalContext.current), if (model.reachable) Ink.dimP3 else StateLook.Tone.amber.text, 15.sp)
        }
        Box(Modifier.size(48.dp).clickable(role = Role.Button, onClick = openSettings), Alignment.Center) {
            Glyph(R.drawable.ic_settings, Ink.dimP3, "Settings", 26.dp)
        }
    }
}

/** Asks whose items to show. Everyone's show until Save. */
@Composable
private fun PersonPrompt(users: List<ActivityFilter.Person>, save: (String?) -> Unit, modifier: Modifier) {
    var person by rememberSaveable { mutableStateOf<String?>(null) }
    var open by remember { mutableStateOf(false) }
    fun pick(id: String?) { person = id; open = false }
    Column(
        modifier.clip(RoundedCornerShape(20.dp)).background(Euclid.color(Euclid.Hue.neutral, 950).color)
            .padding(start = 16.dp, top = 8.dp, end = 12.dp, bottom = 12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Show items for", color = Ink.text, fontSize = 17.sp)
            Box(Modifier.weight(1f)) {
                Row(
                    Modifier.clickable(role = Role.DropdownList) { open = true }.heightIn(min = 48.dp).padding(horizontal = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        "${users.firstOrNull { it.id == person }?.name ?: "Everyone"} ▾", color = Ink.strong, fontSize = 17.sp,
                        fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    )
                }
                DropdownMenu(open, { open = false }) {
                    DropdownMenuItem({ Text("Everyone") }, { pick(null) })
                    users.forEach { u -> DropdownMenuItem({ Text(u.name) }, { pick(u.id) }) }
                }
            }
            FilledTonalButton({ save(person) }) { Text("Save") }
        }
        Text("You can change this in Settings.", color = Ink.dim, fontSize = 13.sp)
    }
}

@Composable
private fun Empty(model: BoardModel, modifier: Modifier) {
    if (!model.reachable) {
        Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("This server is on your tailnet. Connect Tailscale on this phone, then come back.", color = Ink.text, fontSize = 17.sp)
            FilledTonalButton(model::openTailscale) { Text("Open Tailscale") }
        }
    } else if (model.status.lastOK != null) {
        Text("Nothing is running, and nothing needs you.", modifier, color = Ink.dim, fontSize = 17.sp)
    }
}

/** Text in a tone, in Display P3. */
@Composable
fun ToneText(text: String, color: Euclid.P3, size: TextUnit, modifier: Modifier = Modifier) =
    Text(text, modifier.tinted(color), color = Color.White, fontSize = size)

/** A swipe to the start clears a failure. */
@Composable
private fun Clearable(item: ActivityItem, clear: () -> Unit, row: @Composable () -> Unit) {
    if (!ActivityStore.clearable(item)) return row()
    val state = rememberSwipeToDismissBoxState()
    SwipeToDismissBox(
        state,
        backgroundContent = {
            if (state.dismissDirection == SwipeToDismissBoxValue.EndToStart) {
                Box(Modifier.fillMaxSize().background(Euclid.color(Euclid.Hue.neutral, 700).color).padding(end = 20.dp), Alignment.CenterEnd) {
                    Text("Clear", color = Ink.strong, fontSize = 17.sp)
                }
            }
        },
        enableDismissFromStartToEnd = false,
        onDismiss = { clear() },
    ) { Box(Modifier.background(Color.Black)) { row() } }
}

@Composable
private fun PressRow(model: BoardModel, item: ActivityItem, now: Instant, clock: State<Double>, still: Boolean, modifier: Modifier) {
    val context = LocalContext.current
    val touch = remember { MutableInteractionSource() }
    val pressed by touch.collectIsPressedAsState()
    var menu by remember { mutableStateOf(false) }
    val revealed = item.key in model.revealed
    val hidden = item.isPrivate && !revealed
    val links = if (hidden) emptyList() else item.links.orEmpty()
    val share = (item.webURL ?: item.url)?.takeIf { !hidden && it.startsWith("http", ignoreCase = true) }
    val hasMenu = links.isNotEmpty() || share != null || item.unread
    Box {
        RowView(
            item, revealed, model.directory, now, clock, still,
            Modifier.combinedClickable(
                touch, indication = null, role = Role.Button,
                onLongClickLabel = if (hasMenu) "Show actions" else null, onLongClick = if (hasMenu) ({ menu = true }) else null,
            ) { model.tap(item) }
                .semantics {
                    if (ActivityStore.clearable(item)) {
                        customActions = listOf(CustomAccessibilityAction("Clear") { model.store.clearError(item); true })
                    }
                }
                .graphicsLayer { alpha = if (pressed) 0.5f else 1f }
                .then(modifier),
        )
        DropdownMenu(menu, { menu = false }, offset = DpOffset(80.dp, 0.dp)) {
            @Composable fun entry(label: String, act: () -> Unit) = DropdownMenuItem({ Text(label) }, { menu = false; act() })
            links.forEach { l -> entry(l.label) { model.open(l.url) } }
            share?.let { u -> entry("Share") { share(context, u) } }
            if (item.unread) entry("Mark as read") { model.store.markRead(item) }
        }
    }
}

private fun share(context: Context, url: String) {
    val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, url)
    context.startActivity(Intent.createChooser(send, null))
}

@Composable
fun RowView(
    item: ActivityItem, revealed: Boolean, directory: ActivityDirectory, now: Instant, clock: State<Double>, still: Boolean,
    modifier: Modifier = Modifier,
) {
    val text = RowText(item, revealed = revealed, now = now)
    val look = StateLook(item)
    val icon = remember(item, directory) { RowIcon.of(item, directory) }
    // A title's emoji stands in for a missing icon, and then leaves the title.
    val emoji = if (icon == null && !text.redacted) RowText.prefixEmoji(text.title) else null
    Row(modifier.fillMaxWidth().heightIn(min = 60.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        RowLights(item, clock, still)
        Box(Modifier.size(34.dp), Alignment.Center) {
            if (emoji != null) Text(emoji.emoji, Modifier.clearAndSetSemantics {}, fontSize = 24.sp, softWrap = false)
            else IconView(icon, item)
        }
        Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(
                    emoji?.rest ?: text.title, Modifier.weight(1f, fill = false), if (item.state == ActivityItem.State.idle) Ink.dim else Ink.text,
                    fontSize = 17.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                if (item.unread) Dot()
                if (item.pinned) Glyph(R.drawable.ic_push_pin, Ink.dimP3, "pinned", 14.dp)
            }
            Text(
                (text.parts + age(item.updatedAt, now)).joinToString(" · "),
                color = Ink.dim, fontSize = 13.sp, lineHeight = 18.sp, maxLines = 1, overflow = TextOverflow.Ellipsis,
            )
            val p = item.progress
            if (p != null && item.state == ActivityItem.State.running && !text.redacted) {
                Progress(p, p3(item.color) ?: look.ledTone.led)
            }
        }
        look.symbol?.let { s ->
            Box(Modifier.width(24.dp), Alignment.Center) {
                Glyph(Symbols.of(s), look.rowTone.text, item.knownReason?.rawValue ?: item.state.rawValue, 18.dp)
            }
        }
    }
}

@Composable
private fun Dot() = Spacer(
    Modifier.size(7.dp).semantics { contentDescription = "unread" }.tinted(StateLook.Tone.green.led).background(Color.White, CircleShape),
)

@Composable
private fun Progress(value: Double, color: Euclid.P3) = Spacer(
    Modifier.padding(top = 3.dp, bottom = 4.dp).fillMaxWidth().height(4.dp)
        .semantics { progressBarRangeInfo = ProgressBarRangeInfo(value.toFloat(), 0f..1f) }
        .drawBehind {
            val r = size.height / 2
            drawRoundRect(Ink.line, cornerRadius = CornerRadius(r))
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply { setColor(color.pack()) }
            val w = size.width * value.coerceIn(0.0, 1.0).toFloat()
            drawIntoCanvas { it.nativeCanvas.drawRoundRect(0f, 0f, w, size.height, r, r, paint) }
        },
)

internal fun age(d: Instant, now: Instant): String {
    val s = now.timeIntervalSince(d)
    return when {
        s < 60 -> "now"
        s < 3600 -> "${(s / 60).toInt()}m"
        s < 86400 -> "${(s / 3600).toInt()}h"
        else -> "${(s / 86400).toInt()}d"
    }
}
