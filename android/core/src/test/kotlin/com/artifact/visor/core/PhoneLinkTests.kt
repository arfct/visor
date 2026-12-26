package com.artifact.visor.core

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Test

class PhoneLinkTests {
    private fun tried(url: String?, web: String?) = PhoneLink.candidates(url, web).map { (if (it.appOnly) "app " else "") + it.url }

    @Test fun testDiscordOpensInItsAppByUniversalLink() {
        val want = listOf("app https://discord.com/channels/1/2", "discord://-/channels/1/2", "https://discord.com/channels/1/2")
        assertEquals(want, tried("discord://-/channels/1/2", "https://discord.com/channels/1/2"))
        assertEquals(want, tried("discord://-/channels/1/2", null))
    }

    @Test fun testOtherLinks() {
        assertEquals(listOf("https://github.com/a/b/1"), tried("https://github.com/a/b/1", null)) // a plain open follows app links too
        assertEquals(listOf("things:///show?id=1"), tried("things:///show?id=1", null))
        for (bad in listOf("file:///etc/hosts", "javascript:alert(1)", "visor://item?key=a")) assertEquals(emptyList<String>(), tried(bad, null))
        assertEquals(emptyList<String>(), tried(null, null))
    }

    @Test fun testItemLinkRoundTrips() {
        val key = "mag/hermes/a b&c=d/é"
        assertEquals(key, PhoneLink.itemKey(PhoneLink.item(key)!!))
        assertNull(PhoneLink.itemKey("visor://open"))
    }
}
