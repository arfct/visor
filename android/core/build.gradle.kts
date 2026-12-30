plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
}

// The part of Sources/VisorCore a phone uses, as pure Kotlin: no Android dependencies, so all of it
// runs under plain JUnit.
kotlin {
    jvmToolchain(21)
}

dependencies {
    api(libs.kotlinx.coroutines.core)
    api(libs.kotlinx.serialization.json)
    api(libs.okhttp)
    testImplementation(libs.junit.jupiter)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.okhttp.mockwebserver)
    testRuntimeOnly(libs.junit.platform.launcher)
}

tasks.withType<Test> {
    useJUnitPlatform()
    // The Swift tests' fixtures, read in place so the two suites can't drift.
    val fixtures = rootDir.parentFile.resolve("Tests/VisorCoreTests/Fixtures")
    inputs.dir(fixtures)
    inputs.dir(rootDir.parentFile.resolve("Tests/Fixtures/activity"))
    inputs.dir(rootDir.parentFile.resolve("App/Sounds"))
    systemProperty("visor.fixtures", fixtures.absolutePath)
}
