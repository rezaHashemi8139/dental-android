package ir.dental.mobile.format

import ir.dental.mobile.bridge.BridgeFailure

/**
 * Every Persian text of the app by its key, from app/src/main/assets/texts, which tool/l10n/sync_locale.js makes. One line each:
 * the key, a tab and the text.
 */
object Texts {
    private var all = emptyMap<String, String>()

    fun load(lines: Sequence<String>) {
        all = lines.associate { it.substringBefore('\t') to it.substringAfter('\t') }
    }

    operator fun get(key: String): String? = all[key]
}

/** The text of [key], a key this app knows, with [values] in the place of its `{{names}}`. */
fun t(key: String, vararg values: Pair<String, Any>): String = fill(Texts[key] ?: key, values.asList())

/** The text of a key from the computer; null when this app does not have it. */
fun known(key: String): String? = Texts[key]

/** An unknown key shows the general message, never the key. */
fun textOf(failure: BridgeFailure): String =
    fill(Texts[failure.key] ?: t(BridgeFailure.unexpected.key), failure.values.toList())

private fun fill(text: String, values: List<Pair<String, Any>>) =
    values.fold(text) { filled, (name, value) -> filled.replace("{{$name}}", value.toString()) }
