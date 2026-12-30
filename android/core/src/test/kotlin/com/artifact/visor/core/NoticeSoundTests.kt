package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Test
import java.io.File

class NoticeSoundTests {
    /** A channel whose sound is missing plays nothing, with no error, so the files are checked here. */
    @Test fun everyThemeHasItsFiles() {
        val named = NoticeSound.entries.flatMap { s -> ChatNotice.Change.entries.mapNotNull(s::file) }
        val there = File(System.getProperty("visor.fixtures")).resolve("../../../App/Sounds").list()!!.filter { it.endsWith(".wav") }
        assertEquals(there.sorted(), named.sorted())
        assertNull(NoticeSound.system.file(ChatNotice.Change.done))
        assertEquals("paper-input.wav", NoticeSound.paper.file(ChatNotice.Change.input))
    }
}
