# ==============================================================================
# General Attributes & Debugging Info
# ==============================================================================
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile

# ==============================================================================
# Android WebKit / JavaScriptInterface (KaTeX & Mermaid Rendering Bridges)
# ==============================================================================
-keepattributes JavascriptInterface
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}
-keepclassmembers class page.modex.app.** {
    @android.webkit.JavascriptInterface <methods>;
}
-keep class page.modex.app.**$*Bridge* { *; }
-dontwarn androidx.webkit.**

# ==============================================================================
# kotlinx.serialization (JsonObject / dynamic JSON & any @Serializable models)
# ==============================================================================
-if @kotlinx.serialization.Serializable class **
-keepclassmembers class <1> {
    static <1>$Companion Companion;
}
-keepnames class *$$serializer { *; }
-keepclassmembers class *$$serializer {
    public static final *** INSTANCE;
}
-dontwarn kotlinx.serialization.**

# ==============================================================================
# Network: OkHttp 4.12.0 & Okio
# ==============================================================================
-dontwarn okhttp3.internal.platform.**
-dontwarn org.conscrypt.**
-dontwarn org.bouncycastle.**
-dontwarn org.openjsse.**
-dontwarn okhttp3.**
-dontwarn okio.**

# ==============================================================================
# Kotlin Coroutines
# ==============================================================================
-keepnames class kotlinx.coroutines.internal.MainDispatcherFactory {}
-keepnames class kotlinx.coroutines.CoroutineExceptionHandler {}
-dontwarn kotlinx.coroutines.**

# ==============================================================================
# ZXing Android Embedded (QR Code Scanner & Generator)
# ==============================================================================
-keep class com.journeyapps.barcodescanner.** extends android.view.View {
    public <init>(android.content.Context);
    public <init>(android.content.Context, android.util.AttributeSet);
    public <init>(android.content.Context, android.util.AttributeSet, int);
}
-keep class com.google.zxing.qrcode.** { *; }
-keep class com.google.zxing.multi.qrcode.** { *; }
-dontwarn com.journeyapps.barcodescanner.**
-dontwarn com.google.zxing.**

# ==============================================================================
# Coil Image Loading
# ==============================================================================
-dontwarn coil.**

# ==============================================================================
# Strip verbose/debug android.util.Log calls in Release builds
# ==============================================================================
-assumenosideeffects class android.util.Log {
    public static int v(...);
    public static int d(...);
}
