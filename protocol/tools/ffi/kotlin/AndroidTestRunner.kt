// See AndroidTestNames.kt.
package androidx.test.ext.junit.runners

import org.junit.runner.Description
import org.junit.runner.Runner
import org.junit.runner.notification.RunNotifier

class AndroidJUnit4(private val type: Class<*>) : Runner() {
    override fun getDescription(): Description = Description.createSuiteDescription(type)
    override fun run(notifier: RunNotifier) = error("compile only")
}
