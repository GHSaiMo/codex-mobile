package page.modex.app

import android.content.Context
import java.io.File
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive

/**
 * Decoupled lazy-loaded localization engine mirroring Multigravity Android.
 *
 * - Translations live in `assets/i18n/<lang>.json` (with an optional local override layer in
 *   `filesDir/i18n/<lang>.json`).
 * - Simplified Chinese (`AppLang.ZH`) performs ZERO disk IO and returns source strings verbatim.
 * - Missing assets or untranslated keys fall back gracefully (JA -> EN -> source; others -> source).
 */
object L10n {
    enum class AppLang(val prefCode: String, val assetCode: String?) {
        SYSTEM("system", null),
        ZH("zh", null),
        ZH_HANT("zh-Hant", "zh-Hant"),
        EN("en", "en"),
        JA("ja", "ja");

        companion object {
            fun fromPref(pref: String?): AppLang {
                val clean = pref?.trim()?.replace('_', '-')?.lowercase(Locale.ROOT).orEmpty()
                return when {
                    clean.isEmpty() || clean == "system" -> SYSTEM
                    clean == "en" || clean.startsWith("en-") -> EN
                    clean == "ja" || clean.startsWith("ja-") -> JA
                    clean in setOf("zh-hant", "zh-tw", "zh-hk", "zh-mo", "hant", "traditional") ||
                        clean.startsWith("zh-hant-") ||
                        clean.startsWith("zh-tw-") ||
                        clean.startsWith("zh-hk-") ||
                        clean.startsWith("zh-mo-") -> ZH_HANT
                    clean == "zh" || clean.startsWith("zh-") -> ZH
                    else -> SYSTEM
                }
            }
        }
    }

    private val TRADITIONAL_ZH_COUNTRIES = setOf("TW", "HK", "MO")

    @Volatile private var appContext: Context? = null
    @Volatile private var testOverrideDir: File? = null

    private val _currentLangFlow = MutableStateFlow(AppLang.SYSTEM)
    val currentLangFlow: StateFlow<AppLang> = _currentLangFlow.asStateFlow()

    private val _resolvedLangFlow = MutableStateFlow(resolveSystemLocale(Locale.getDefault()))
    val resolvedLangFlow: StateFlow<AppLang> = _resolvedLangFlow.asStateFlow()

    private val loadedDicts = ConcurrentHashMap<AppLang, Map<String, String>>()
    private val langLoadLocks = ConcurrentHashMap<AppLang, Any>()
    private val prewarmScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prewarmStarted = AtomicBoolean(false)

    @Volatile private var overrideDirScanned: Boolean = false
    @Volatile private var overrideCodes: Set<String> = emptySet()

    private data class ResolvedLangCache(
        val selected: AppLang,
        val defaultLocale: Locale,
        val resolved: AppLang,
    )

    @Volatile private var resolvedLangCache: ResolvedLangCache? = null

    fun init(context: Context) {
        val ctx = context.applicationContext ?: context
        appContext = ctx
        if (!prewarmStarted.compareAndSet(false, true)) return
        val effective = currentLang
        if (effective == AppLang.ZH) return
        prewarmScope.launch {
            scanOverrideDir(ctx)
            prewarmLangAndFallback(effective)
        }
    }

    fun prewarmCurrentLangAsync() {
        resolvedLangCache = null
        val effective = currentLang
        _resolvedLangFlow.value = effective
        val ctx = appContext ?: return
        if (effective == AppLang.ZH) return
        prewarmScope.launch {
            if (!overrideDirScanned) scanOverrideDir(ctx)
            prewarmLangAndFallback(effective)
        }
    }

    fun setLanguage(lang: AppLang) {
        _currentLangFlow.value = lang
        resolvedLangCache = null
        val effective = currentLang
        _resolvedLangFlow.value = effective
        val ctx = appContext
        if (ctx != null && effective != AppLang.ZH) {
            prewarmScope.launch {
                if (!overrideDirScanned) scanOverrideDir(ctx)
                prewarmLangAndFallback(effective)
            }
        }
    }

    fun setLanguagePreference(pref: String) {
        setLanguage(AppLang.fromPref(pref))
    }

    fun getLanguagePreference(): String = _currentLangFlow.value.prefCode

    val selectedLang: AppLang
        get() = _currentLangFlow.value

    /** Effective resolved language (always one of ZH, ZH_HANT, EN, JA; never SYSTEM). */
    val currentLang: AppLang
        get() =
            when (val selected = _currentLangFlow.value) {
                AppLang.ZH,
                AppLang.ZH_HANT,
                AppLang.EN,
                AppLang.JA -> selected
                AppLang.SYSTEM -> {
                    val locale = Locale.getDefault()
                    val cached = resolvedLangCache
                    if (cached != null && cached.selected == selected && cached.defaultLocale == locale) {
                        cached.resolved
                    } else {
                        resolveSystemLocale(locale).also { resolved ->
                            resolvedLangCache = ResolvedLangCache(selected, locale, resolved)
                        }
                    }
                }
            }

    val isSimplifiedChinese: Boolean
        get() = currentLang == AppLang.ZH

    val isTraditionalChinese: Boolean
        get() = currentLang == AppLang.ZH_HANT

    val isChinese: Boolean
        get() = currentLang == AppLang.ZH || currentLang == AppLang.ZH_HANT

    val isEnglish: Boolean
        get() = currentLang == AppLang.EN

    val isJapanese: Boolean
        get() = currentLang == AppLang.JA

    fun assetCodeFor(lang: AppLang): String? = lang.assetCode

    fun clearPackCache(lang: AppLang? = null) {
        overrideDirScanned = false
        overrideCodes = emptySet()
        resolvedLangCache = null
        if (lang == null) {
            loadedDicts.clear()
        } else {
            loadedDicts.remove(lang)
        }
    }

    internal fun loadedLangsForTest(): Set<AppLang> = loadedDicts.keys.toSet()

    internal fun setOverrideDirectoryForTest(dir: File?) {
        testOverrideDir = dir
        clearPackCache()
    }

    fun t(chinese: String): String {
        if (chinese.isEmpty()) return chinese
        val lang = currentLang
        if (lang == AppLang.ZH) return chinese
        loadDictFor(lang)[chinese]?.let { return it }
        if (lang == AppLang.JA) {
            loadDictFor(AppLang.EN)[chinese]?.let { return it }
        }
        return chinese
    }

    fun format(chinese: String, vararg args: Any): String {
        val translated = t(chinese)
        if (args.isEmpty()) return translated
        val locale =
            when (currentLang) {
                AppLang.ZH -> Locale.SIMPLIFIED_CHINESE
                AppLang.ZH_HANT -> Locale.TRADITIONAL_CHINESE
                AppLang.JA -> Locale.JAPANESE
                AppLang.EN,
                AppLang.SYSTEM -> Locale.US
            }
        return runCatching { String.format(locale, translated, *args) }.getOrDefault(translated)
    }

    private fun resolveSystemLocale(locale: Locale): AppLang {
        val lang = locale.language.lowercase(Locale.ROOT)
        val script = locale.script
        val country = locale.country.uppercase(Locale.ROOT)
        val tag = locale.toLanguageTag().replace('_', '-').lowercase(Locale.ROOT)
        return when {
            lang == "zh" -> {
                val isHant =
                    script.equals("Hant", ignoreCase = true) ||
                        (!script.equals("Hans", ignoreCase = true) &&
                            (country in TRADITIONAL_ZH_COUNTRIES ||
                                tag.startsWith("zh-hant") ||
                                tag.startsWith("zh-tw") ||
                                tag.startsWith("zh-hk") ||
                                tag.startsWith("zh-mo")))
                if (isHant) AppLang.ZH_HANT else AppLang.ZH
            }
            lang == "ja" -> AppLang.JA
            lang == "en" -> AppLang.EN
            else -> AppLang.EN
        }
    }

    private fun scanOverrideDir(ctx: Context) {
        val found =
            runCatching {
                    val dir = File(ctx.filesDir, "i18n")
                    if (!dir.isDirectory) emptySet()
                    else
                        dir.listFiles()
                            ?.asSequence()
                            ?.filter { it.isFile && it.name.endsWith(".json") }
                            ?.map { it.name.removeSuffix(".json") }
                            ?.toSet()
                            ?: emptySet()
                }
                .getOrDefault(emptySet())
        overrideCodes = found
        overrideDirScanned = true
    }

    private fun prewarmLangAndFallback(lang: AppLang) {
        val targets =
            if (lang == AppLang.JA) listOf(AppLang.JA, AppLang.EN) else listOf(lang)
        for (target in targets) {
            val code = assetCodeFor(target) ?: continue
            val hasOverride = code in overrideCodes
            if (hasOverride || !loadedDicts.containsKey(target)) {
                loadDictFor(target, forceReload = hasOverride)
            }
        }
    }

    private fun isOnAndroidMainThread(): Boolean =
        runCatching {
                val looper = android.os.Looper.myLooper()
                looper != null && looper == android.os.Looper.getMainLooper()
            }
            .getOrDefault(false)

    private fun readLocalePackRaw(code: String): String? {
        // 0. Test override hook for JVM unit tests
        testOverrideDir?.let { dir ->
            val override = File(dir, "$code.json")
            if (override.isFile && override.canRead()) {
                return runCatching { override.readText(Charsets.UTF_8) }.getOrNull()
            }
        }

        val ctx = appContext
        if (ctx != null) {
            // 1. Optional local override cache (`filesDir/i18n/<code>.json`)
            val checkOverrideNow =
                !isOnAndroidMainThread() || (overrideDirScanned && code in overrideCodes)
            if (checkOverrideNow) {
                runCatching {
                    val overrideFile = File(File(ctx.filesDir, "i18n"), "$code.json")
                    if (overrideFile.isFile && overrideFile.canRead()) {
                        return overrideFile.readText(Charsets.UTF_8)
                    }
                }
            }
            // 2. Bundled APK asset (`assets/i18n/<code>.json`)
            runCatching {
                ctx.assets.open("i18n/$code.json").bufferedReader(Charsets.UTF_8).use {
                    return it.readText()
                }
            }
        }

        // 3. Pure JVM unit-test fallback
        val candidates =
            listOf(
                File("src/main/assets/i18n/$code.json"),
                File("app/src/main/assets/i18n/$code.json"),
                File("android/app/src/main/assets/i18n/$code.json"),
            )
        for (file in candidates) {
            if (file.isFile && file.canRead()) {
                return runCatching { file.readText(Charsets.UTF_8) }.getOrNull()
            }
        }
        val stream = L10n::class.java.classLoader?.getResourceAsStream("i18n/$code.json")
        if (stream != null) {
            return runCatching { stream.bufferedReader(Charsets.UTF_8).use { it.readText() } }
                .getOrNull()
        }
        return null
    }

    private fun parseLocaleJson(raw: String): Map<String, String> {
        val root =
            runCatching { Json.parseToJsonElement(raw) as? JsonObject }.getOrNull()
                ?: return emptyMap()
        val source = (root["dict"] as? JsonObject) ?: root
        val map = HashMap<String, String>(source.size + 16)
        for ((k, v) in source) {
            val str = runCatching { v.jsonPrimitive.contentOrNull }.getOrNull() ?: continue
            map[k] = str
        }
        return map
    }

    private fun loadDictFor(lang: AppLang, forceReload: Boolean = false): Map<String, String> {
        val code = assetCodeFor(lang) ?: return emptyMap()
        if (!forceReload) {
            loadedDicts[lang]?.let { return it }
        }
        val lock = langLoadLocks.computeIfAbsent(lang) { Any() }
        synchronized(lock) {
            if (!forceReload) {
                loadedDicts[lang]?.let { return it }
            }
            val raw = readLocalePackRaw(code)
            val parsed = if (raw.isNullOrBlank()) emptyMap() else parseLocaleJson(raw)
            loadedDicts[lang] = parsed
            return parsed
        }
    }
}

/** Extension property returning the localized string for the current app language. */
val String.loc: String
    get() = L10n.t(this)

/** Extension function formatting a localized string template with arguments. */
fun String.loc(vararg args: Any): String = L10n.format(this, *args)
