plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "dev.shutterdrop.app"
    compileSdk = flutter.compileSdkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.shutterdrop.app"
        minSdk = maxOf(flutter.minSdkVersion, 26)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Signing with debug keys for local sideload convenience; configure key.properties for store release.
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    packaging {
        jniLibs {
            // Compress arm64 native libs (libflutter.so / libapp.so) inside APK for dramatic download savings.
            useLegacyPackaging = true
        }
    }

    // Disables Flutter 3.44's dummy CMake NDK auto-download since ShutterDrop has no C/C++ native code.
    externalNativeBuild {
        cmake {
            path = null
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// Strip DWARF debug sections from arm64 release native libs when full NDK isn't installed in Docker.
tasks.configureEach {
    if (name == "mergeReleaseNativeLibs") {
        doLast {
            val stripBin = listOf(
                "/usr/bin/aarch64-linux-gnu-strip",
                "aarch64-linux-gnu-strip",
            ).firstOrNull { path ->
                try {
                    ProcessBuilder(path, "--version").start().waitFor() == 0
                } catch (_: Exception) {
                    false
                }
            }
            if (stripBin != null) {
                outputs.files.forEach { outDir ->
                    if (outDir.exists()) {
                        outDir.walkTopDown()
                            .filter { it.isFile && it.extension == "so" && it.parentFile?.name == "arm64-v8a" }
                            .forEach { soFile ->
                                val beforeMb = soFile.length() / (1024.0 * 1024.0)
                                val proc = ProcessBuilder(stripBin, "--strip-debug", soFile.absolutePath)
                                    .inheritIO()
                                    .start()
                                if (proc.waitFor() == 0) {
                                    val afterMb = soFile.length() / (1024.0 * 1024.0)
                                    println(
                                        String.format(
                                            "Stripped %s: %.2f MB -> %.2f MB",
                                            soFile.name,
                                            beforeMb,
                                            afterMb,
                                        ),
                                    )
                                }
                            }
                    }
                }
            }
        }
    }
}
