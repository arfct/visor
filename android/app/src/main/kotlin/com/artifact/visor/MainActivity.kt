package com.artifact.visor

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.graphics.Color
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.artifact.visor.core.Euclid
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

class MainActivity : ComponentActivity() {
    private val model get() = BoardModel.shared

    private val ask = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        model.readNotifyAllowed()
        if (it[Manifest.permission.ACCESS_LOCAL_NETWORK] == true) model.reconnect()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        WindowCompat.getInsetsController(window, window.decorView).run {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
        if (BuildConfig.DEBUG && intent.getBooleanExtra("demo", false)) {
            model.demo = true
            model.demoAsks = intent.getBooleanExtra("ask", false)
        }
        if (savedInstanceState == null) answer(intent)
        setContent {
            MaterialTheme(colors) {
                LaunchedEffect(model.server) { askForPermissions() }
                BoardView(model)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        answer(intent)
    }

    override fun onStart() {
        super.onStart()
        model.readNotifyAllowed()
        model.start()
    }

    override fun onStop() {
        super.onStop()
        model.pause()
    }

    private fun answer(intent: Intent) {
        // Reopened from Recents, the task still carries the link that first started it.
        if (intent.action != Intent.ACTION_VIEW || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        intent.dataString?.let { model.openLink(it, intent.getStringExtra(url), intent.getStringExtra(web)) }
    }

    /** In one request: Android drops a second one made while the first is on screen. */
    private fun askForPermissions() {
        if (model.demo) return
        val wanted = buildList {
            if (!Prefs.notifyAsked) add(Manifest.permission.POST_NOTIFICATIONS)
            // Android 17 blocks the local network until it's allowed. A tailnet or public server doesn't need it.
            val url = model.server.toHttpUrlOrNull()
            if (Build.VERSION.SDK_INT >= 37 && url != null && Net.needsLocalPermission(url)) add(Manifest.permission.ACCESS_LOCAL_NETWORK)
        }.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        Prefs.notifyAsked = true
        if (wanted.isNotEmpty()) ask.launch(wanted.toTypedArray())
    }

    companion object {
        /** An item's addresses, on a notification's `visor://item` link. */
        const val url = "url"
        const val web = "web"

        private fun gray(step: Int) = Euclid.color(Euclid.Hue.neutral, step).color
        private val colors = darkColorScheme(
            primary = Color.White, onPrimary = Color.Black, background = Color.Black, surface = Color.Black,
            onSurface = gray(150), onSurfaceVariant = gray(400), secondaryContainer = gray(800), onSecondaryContainer = gray(150),
            surfaceContainer = gray(900), surfaceContainerHigh = gray(900),
        )
    }
}
