// Everything about Minicine that isn't Android: file names, track rules, the library, and the device-to-device
// protocol (the same one as macos/Sources/Minicine/Transfer.swift). Plain JVM, so it's tested on a computer.
plugins {
    id("org.jetbrains.kotlin.jvm")
    id("org.jetbrains.kotlin.plugin.serialization")
}
kotlin { jvmToolchain(17) }
dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    api("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
    testImplementation(kotlin("test"))
}
tasks.test { useJUnitPlatform() }
// Talks to a running Mac Minicine (tests/integration/android_interop.py starts one and passes its port and code).
tasks.register<JavaExec>("interop") {
    classpath = sourceSets["main"].runtimeClasspath
    mainClass.set("minicine.HarnessKt")
    standardInput = System.`in`
    args = (project.findProperty("interopArgs") as String? ?: "").split(" ").filter { it.isNotEmpty() }
}
