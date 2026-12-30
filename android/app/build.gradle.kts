// AGP 9 has built-in Kotlin; the kotlin-android plugin must not be applied.
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "com.artifact.visor"
    compileSdk = 37

    defaultConfig {
        applicationId = "com.artifact.visor"
        minSdk = 33
        targetSdk = 37
        versionCode = 1
        versionName = "1.0"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }
}

/** The Mac app's notification sounds as raw resources, whose names can't hold a hyphen. */
abstract class CopySounds : DefaultTask() {
    @get:InputDirectory @get:PathSensitive(PathSensitivity.NAME_ONLY)
    abstract val from: DirectoryProperty

    @get:OutputDirectory
    abstract val into: DirectoryProperty

    @TaskAction
    fun copy() {
        val raw = into.get().asFile.apply { deleteRecursively() }.resolve("raw")
        from.get().asFile.listFiles { f -> f.extension == "wav" }!!.forEach { it.copyTo(raw.resolve(it.name.replace('-', '_'))) }
    }
}

androidComponents.onVariants { variant ->
    val sounds = tasks.register<CopySounds>("copy${variant.name.replaceFirstChar(Char::uppercase)}Sounds") {
        from.set(rootDir.parentFile.resolve("App/Sounds"))
    }
    variant.sources.res?.addGeneratedSourceDirectory(sounds, CopySounds::into)
}

dependencies {
    implementation(project(":core"))
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.okhttp)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidsvg)
    implementation("com.artifact.revision:revision")

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.ui.tooling.preview)
    debugImplementation(libs.androidx.compose.ui.tooling)

    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.platform.launcher)
}

tasks.withType<Test> {
    useJUnitPlatform()
}
