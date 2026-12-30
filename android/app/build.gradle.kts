import com.android.apksig.ApkVerifier
import com.android.build.api.artifact.SingleArtifact
import java.security.KeyStore
import java.security.MessageDigest
import java.security.cert.Certificate

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.local.pure_deficit"
    compileSdk = maxOf(36, flutter.compileSdkVersion)
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        applicationId = "io.github.hzz219.belight"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 23
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val production = signingConfigs.create("production") {
        storeType = "PKCS12"
        keyAlias = "belight"
        storeFile = providers.environmentVariable("BELIGHT_RELEASE_KEYSTORE").orNull
            ?.takeIf { it.isNotBlank() }?.let { file(it) }
        storePassword = providers.environmentVariable("BELIGHT_RELEASE_PASSWORD").orNull
        keyPassword = storePassword
    }

    buildTypes {
        debug { applicationIdSuffix = ".debug" }
        release { signingConfig = production }
    }
}

// Pin the certificate used by the independent application since 2.4.0.
fun Certificate.matchesBeLight(): Boolean =
    MessageDigest.getInstance("SHA-256").digest(encoded).joinToString("") { "%02x".format(it) } ==
        "9b19f30909ed8a191fe6fbbb502c40224d70f52f4bf5d838a98e782dcd3a8e05"

fun verifyBeLightApk(apk: File) {
    val result = ApkVerifier.Builder(apk).build().verify()
    check(result.isVerified && result.signerCertificates.singleOrNull()?.matchesBeLight() == true) {
        "Invalid APK signature or unexpected BeLight certificate."
    }
}

tasks.register("verifyPublishedApk") {
    val apk = providers.gradleProperty("belightApk")
    doLast { verifyBeLightApk(file(apk.get())) }
}

androidComponents.onVariants(androidComponents.selector().withBuildType("release")) { variant ->
    val id = variant.applicationId
    val suffix = variant.name.replaceFirstChar { it.uppercaseChar() }
    val signing = android.signingConfigs.getByName("production")
    val injected = providers.gradleProperty("android.injected.signing.store.file").isPresent
    val verify = tasks.register("verify${suffix}Certificate") {
        doLast {
            check(id.get() == "io.github.hzz219.belight") { "Unexpected release application ID." }
            val valid = !injected && runCatching {
                val store = KeyStore.getInstance(signing.storeType ?: KeyStore.getDefaultType())
                requireNotNull(signing.storeFile).inputStream().use {
                    store.load(it, requireNotNull(signing.storePassword).toCharArray())
                }
                val alias = requireNotNull(signing.keyAlias)
                store.isKeyEntry(alias) && store.getCertificate(alias).matchesBeLight()
            }.getOrDefault(false)
            check(valid) {
                "Missing or incorrect BeLight release signing credentials."
            }
        }
    }
    val outputs = variant.artifacts.get(SingleArtifact.APK)
    val verifyApks = tasks.register("verify${suffix}Apks") {
        inputs.dir(outputs)
        doLast {
            check(id.get() == "io.github.hzz219.belight") { "Unexpected release application ID." }
            val apks = outputs.get().asFile.walkTopDown().filter { it.extension == "apk" }.toList()
            check(apks.isNotEmpty()) { "No release APK found." }
            apks.forEach { verifyBeLightApk(it) }
        }
    }
    tasks.configureEach {
        if (name == "assemble$suffix") dependsOn(verifyApks)
        if (name == "package$suffix" || name == "sign${suffix}Bundle" ||
            name == "validateSigning$suffix") dependsOn(verify)
    }
}

flutter {
    source = "../.."
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    implementation("com.google.mlkit:text-recognition-chinese:16.0.1")
    implementation("com.google.guava:guava:31.1-android")
    implementation("androidx.camera:camera-camera2:1.4.2")
    implementation("androidx.camera:camera-lifecycle:1.4.2")
    implementation("androidx.camera:camera-view:1.4.2")
    implementation("androidx.health.connect:connect-client:1.1.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
}

