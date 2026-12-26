package com.artifact.visor

import android.app.Application
import android.text.format.DateFormat
import com.artifact.revision.Revision
import com.artifact.visor.core.RowText

class VisorApp : Application() {
    override fun onCreate() {
        super.onCreate()
        RowText.bestPattern = { locale, skeleton -> DateFormat.getBestDateTimePattern(locale, skeleton) }
        Prefs.open(this)
        IconFiles.open(this)
        BoardModel.shared = BoardModel(this)
        Revision.configure(this, product = "visor")
    }
}
