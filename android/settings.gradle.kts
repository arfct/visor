pluginManagement {
    repositories {
        google()
        gradlePluginPortal()
        mavenCentral()
    }
}

dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "visor-android"

// Revision, the feedback sheet, from an arfct/revision checkout: -Prevision.dir=<checkout> or REVISION_DIR,
// else <repo root>/../revision.
val revisionDir = (providers.gradleProperty("revision.dir").orNull ?: System.getenv("REVISION_DIR"))?.let(::file)
    ?: rootDir.parentFile.resolveSibling("revision")
require(revisionDir.resolve("android").isDirectory) { "No arfct/revision checkout at $revisionDir: clone it there or set REVISION_DIR" }
includeBuild(revisionDir.resolve("android"))

include(":core")
include(":app")
