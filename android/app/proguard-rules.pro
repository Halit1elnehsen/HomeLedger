# WebView calls this bridge method by its JavaScript interface name.
-keepattributes *Annotation*
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}
