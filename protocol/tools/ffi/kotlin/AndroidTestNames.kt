// The three Android names BillDeviceTest.kt uses, so that kotlin.sh compiles
// it against the generated binding with no Android SDK. Nothing here runs:
// aar-device.sh builds the same file against the real androidx.test.
package androidx.test.platform.app

object InstrumentationRegistry {
    class Arguments {
        fun getString(key: String): String? = error("compile only: $key")
    }
    fun getArguments(): Arguments = error("compile only")
}
