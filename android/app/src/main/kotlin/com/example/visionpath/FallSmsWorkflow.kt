package com.example.visionpath

import java.text.DateFormat
import java.util.Date
import java.util.Locale

/** Service-owned dispatch. All entry points and location completions run on the main looper. */
internal class FallSmsWorkflow(
    private val claim: (Long) -> Boolean,
    private val enabled: () -> Boolean,
    private val contact: () -> String?,
    private val permitted: () -> Boolean,
    private val locate: (((String?) -> Unit)) -> Unit,
    private val send: (Long, String, String) -> Unit,
    private val report: (Long, String) -> Unit
) {
    fun expire(id: Long) {
        if (!claim(id)) return
        if (!enabled()) { report(id, "Automatic message disabled. No SMS sent."); return }
        if (contact() == null) { report(id, "No valid emergency contact. No SMS sent."); return }
        if (!permitted()) { report(id, "SMS permission unavailable. No SMS sent."); return }
        report(id, "Getting location for emergency SMS.")
        var completed = false
        val complete: (String?) -> Unit = finish@{ location ->
            if (completed) return@finish
            completed = true
            val number = contact()
            if (!enabled() || number == null || !permitted()) {
                report(id, "Dispatch settings or permissions changed. No SMS sent.")
            } else {
                val time = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.LONG, Locale.getDefault()).format(Date(id))
                val text = "EMERGENCY ALERT - VisionPath AI\nA possible fall or phone drop was detected. " +
                    "The user did not respond to the countdown. Please contact the user immediately.\n" +
                    (location ?: "Location unavailable.") + "\nEvent time: $time\nAutomatic emergency alert from VisionPath AI."
                try { send(id, number, text) }
                catch (ex: Exception) { report(id, "SMS submission failed: ${ex.message ?: ex.javaClass.simpleName}") }
            }
        }
        try { locate(complete) } catch (_: Exception) { complete(null) }
    }
}
