package com.duckremote.app

import org.junit.Assert.assertEquals
import org.junit.Test

class ChosenLanguageTest {
    @Test
    fun `the last part of the kept looks is the language`() {
        assertEquals("en", ChosenLanguage.tagOf("medium-full-normal-on-en"))
        assertEquals("zh-Hant", ChosenLanguage.tagOf("small-wide-slow-off-hant"))
        assertEquals("zh-Hans", ChosenLanguage.tagOf("small-wide-slow-off-hans"))
    }

    @Test
    fun `looks kept by older versions stay simplified Chinese`() {
        for (looks in listOf(null, "", "medium-full-normal-on")) assertEquals("zh-Hans", ChosenLanguage.tagOf(looks))
    }
}
