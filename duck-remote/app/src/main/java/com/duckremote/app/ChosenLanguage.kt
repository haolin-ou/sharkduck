package com.duckremote.app

import android.content.Context
import android.content.res.Configuration
import java.util.Locale

/** The language picked in the controller's menu, for the app's own screens. */
object ChosenLanguage {
    const val KEY = "looks"
    private const val STORE = "looks"
    private val TAGS = mapOf("hant" to "zh-Hant", "en" to "en")

    fun store(context: Context) = context.getSharedPreferences(STORE, Context.MODE_PRIVATE)

    /** The language is the last part of the kept looks: "medium-full-normal-on-en". Anything else is simplified Chinese. */
    fun tagOf(looks: String?): String = TAGS[looks?.substringAfterLast('-')] ?: "zh-Hans"

    fun text(context: Context, id: Int): String {
        val locale = Locale.forLanguageTag(tagOf(store(context).getString(KEY, null)))
        val configuration = Configuration(context.resources.configuration).apply { setLocale(locale) }
        return context.createConfigurationContext(configuration).getString(id)
    }
}
