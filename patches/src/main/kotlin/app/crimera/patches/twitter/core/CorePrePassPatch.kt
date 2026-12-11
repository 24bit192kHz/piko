/*
 * Copyright (C) 2026 piko <https://github.com/crimera/piko>
 *
 * See the included NOTICE file for GPLv3 §7(b) terms that apply to this code.
 */

package app.crimera.patches.twitter.core

import app.crimera.patches.twitter.utils.Constants.COMPATIBILITY_X
import app.morphe.patcher.Fingerprint
import app.morphe.patcher.extensions.InstructionExtensions.addInstructions
import app.morphe.patcher.patch.PatchException
import app.morphe.patcher.patch.bytecodePatch
import app.morphe.patcher.patch.resourcePatch
import app.morphe.util.inputStreamFromBundledResource

private const val CORE_CLASS = "Lapp/morphe/extension/twitter/core/PikoCore;"

/** The Jackson entry every JSON response (and every cached replay) parses through. */
private const val JACKSON_CLASS = "/fasterxml/jackson/core/"

private object InputStreamFingerprint : Fingerprint(
    definingClass = JACKSON_CLASS,
    parameters = listOf("Ljava/io/InputStream"),
    custom = { methodDef, _ ->
        methodDef.returnType.contains(JACKSON_CLASS)
    },
)

/** The ABIs the Rust core is built for (X ships native code for these two). */
private val CORE_ABIS = listOf("arm64-v8a", "armeabi-v7a")

/**
 * Puts the compiled Rust core (`libpiko_core.so`) into the patched APK, for each ABI it is built for,
 * next to the app's own libs. The .so files are built from `core/` (see the repo's build script) and
 * travel in the patch bundle under `twitter/native/`. Without one the app takes the Java path.
 */
val coreResourcePatch =
    resourcePatch {
        execute {
            var written = 0
            for (abi in CORE_ABIS) {
                val lib = "lib/$abi/libpiko_core.so"
                val input = inputStreamFromBundledResource("twitter/native", lib) ?: continue
                val target = get(lib, copy = false)
                target.parentFile?.mkdirs()
                input.use { i -> target.outputStream().use { i.copyTo(it) } }
                written++
            }
            if (written == 0) {
                throw PatchException(
                    "libpiko_core.so is not in the patch bundle resources. Build the Rust core first " +
                        "(core/ → libpiko_core.so), see core/README.md.",
                )
            }
        }
    }

/**
 * The Rust decision core: one pass over every response (the Jackson InputStream
 * every JSON parse goes through, the same site "Log server response" uses)
 * publishes a verdict per timeline entry before X parses it. The injected
 * `checkEntry` then answers from the core in one call, instead of walking the
 * parsed models with reflection; entries with no verdict (a timeline replayed
 * from a cache, or the library missing) still take the Java path, so behavior
 * is identical to the original build.
 */
@Suppress("unused")
val corePrePassPatch =
    bytecodePatch(
        name = "Rust decision core",
        description = "Timeline verdicts are computed by one native pass over each response " +
            "(hide ads, sponsored posts, blocked countries, mutes) instead of per-entry reflection.",
    ) {
        compatibleWith(COMPATIBILITY_X)
        dependsOn(coreResourcePatch)

        execute {
            InputStreamFingerprint.method.addInstructions(
                0,
                """
                invoke-static {p1}, $CORE_CLASS->preParse(Ljava/io/InputStream;)Ljava/io/InputStream;
                move-result-object p1
                """.trimIndent(),
            )
        }
    }
