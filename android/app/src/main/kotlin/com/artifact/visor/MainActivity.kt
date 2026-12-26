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

    private val askLocal = registerForActivityResult(ActivityResultContracts.RequestPermission()) { if (it) model.reconnect() }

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
                LaunchedEffect(model.server) { askForLocalNetwork() }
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
        model.start()
    }

    override fun onStop() {
        super.onStop()
        model.pause()
    }

    private fun answer(intent: Intent) {
        // Reopened from Recents, the task still carries the link that first started it.
        if (intent.action != Intent.ACTION_VIEW || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        intent.dataString?.let(model::openLink)
    }

    /** Android 17 blocks the local network until it's allowed. A tailnet or public server doesn't need it. */
    private fun askForLocalNetwork() {
        if (Build.VERSION.SDK_INT < 37 || model.demo) return
        val url = model.server.toHttpUrlOrNull() ?: return
        val p = Manifest.permission.ACCESS_LOCAL_NETWORK
        if (Net.needsLocalPermission(url) && checkSelfPermission(p) != PackageManager.PERMISSION_GRANTED) askLocal.launch(p)
    }

    private companion object {
        fun gray(step: Int) = Euclid.color(Euclid.Hue.neutral, step).color
        val colors = darkColorScheme(
            primary = Color.White, onPrimary = Color.Black, background = Color.Black, surface = Color.Black,
            onSurface = gray(150), onSurfaceVariant = gray(400), secondaryContainer = gray(800), onSecondaryContainer = gray(150),
            surfaceContainer = gray(900), surfaceContainerHigh = gray(900),
        )
    }
}
