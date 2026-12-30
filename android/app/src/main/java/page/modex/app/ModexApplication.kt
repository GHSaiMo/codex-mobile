package page.modex.app

import android.app.Application
import android.content.res.Configuration
import page.modex.app.markdown.CodeSyntaxHighlighter
import page.modex.app.markdown.KaTeXRenderEngine
import page.modex.app.markdown.MermaidRenderEngine

class ModexApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        val savedLang =
            runCatching { getSharedPreferences("interface", 0).getString("appLanguage", "system") }
                .getOrNull()
                ?: "system"
        L10n.setLanguagePreference(savedLang)
        L10n.init(this)
        ModexCache.init(this)
        AppUpdateInstaller.init(this)
        ModexImageCache.init()
        KaTeXRenderEngine.init(this)
        MermaidRenderEngine.init()
        CodeSyntaxHighlighter.init()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        L10n.prewarmCurrentLangAsync()
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        ModexCache.onTrimMemory(level)
    }

    override fun onLowMemory() {
        super.onLowMemory()
        ModexCache.clearMemoryOnly()
    }
}
