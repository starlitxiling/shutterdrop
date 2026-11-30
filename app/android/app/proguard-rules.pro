# Keep ShutterDrop Kotlin & Android entrypoints + Flutter engine JNI symbols intact under R8
-keep class dev.shutterdrop.** { *; }
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.embedding.** { *; }

-keepclassmembers class * {
    @androidx.annotation.Keep <fields>;
    @androidx.annotation.Keep <methods>;
}

-dontwarn com.google.android.play.core.**
-dontwarn java.awt.**
-dontwarn javax.naming.**
