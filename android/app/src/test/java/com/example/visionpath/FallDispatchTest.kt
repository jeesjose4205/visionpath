package com.example.visionpath

import android.Manifest
import android.app.Application
import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorManager
import android.location.Location
import android.location.LocationManager
import android.os.Looper
import android.os.SystemClock
import android.telephony.SmsManager
import org.json.JSONArray
import org.json.JSONObject
import org.junit.*
import org.junit.Assert.*
import org.junit.runner.RunWith
import org.robolectric.*
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowSensor
import org.robolectric.shadows.ShadowSubscriptionManager
import java.time.Duration

@RunWith(RobolectricTestRunner::class)
@Config(sdk=[28], manifest=Config.NONE)
class FallDispatchTest {
    private val app: Application = RuntimeEnvironment.getApplication()
    private val prefs get() = app.getSharedPreferences("FlutterSharedPreferences",Context.MODE_PRIVATE)
    private val state get() = app.getSharedPreferences("motion",Context.MODE_PRIVATE)
    private val location get() = app.getSystemService(LocationManager::class.java)
    private lateinit var service: FallMonitorService
    @Suppress("DEPRECATION")
    private val sms get() = shadowOf(SmsManager.getSmsManagerForSubscriptionId(1))
    private fun advance(sec: Long) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(sec))
    private fun setting(key:String, value:Boolean) { prefs.edit().putBoolean("flutter.setting.$key",value).commit() }
    @Before fun setup() {
        val sensors = shadowOf(app.getSystemService(SensorManager::class.java))
        for (type in listOf(Sensor.TYPE_ACCELEROMETER,Sensor.TYPE_GYROSCOPE)) sensors.addSensor(ShadowSensor.newInstance(type))
        shadowOf(app).grantPermissions(Manifest.permission.SEND_SMS,Manifest.permission.ACCESS_FINE_LOCATION)
        ShadowSubscriptionManager.setDefaultSmsSubscriptionId(1)
        shadowOf(location).setProviderEnabled(LocationManager.GPS_PROVIDER,true)
        for (key in listOf("fallEnabled","backgroundFall","fallAutoSos")) setting(key,true)
        val json = JSONArray().put(JSONObject().put("phone","5550100100").toString())
        prefs.edit().putString("flutter.emergency_contacts","VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIGxpc3Qu!$json").commit()
        service=Robolectric.buildService(FallMonitorService::class.java).create().get()
        service.onStartCommand(Intent().putExtra("countdown",2).putExtra("allowAuto",true),0,1)
        assertTrue(FallMonitorService.running)
        sms.clearLastSentMultipartTextMessageParams()
        FallMonitorService.onEvent=null
        advance(1)
    }
    @After fun stop() { service.onDestroy() }
    private fun alert() { service.possibleDrop(); advance(2) }
    private fun body() = sms.lastSentMultipartTextMessageParams!!.parts.joinToString("")
    private fun fix(age:Long) = Location(LocationManager.GPS_PROVIDER).apply {
        latitude=10.5; longitude=76.2; accuracy=12f
        time=System.currentTimeMillis()-age
        elapsedRealtimeNanos=SystemClock.elapsedRealtimeNanos()-age*1_000_000
    }
    @Test fun detachedCountdownSendsWithFreshLocationAndDoesNotResubmit() {
        alert()
        shadowOf(location).simulateLocation(fix(0))
        advance(1)
        assertTrue(body().contains("Current location: 10.5, 76.2"))
        assertTrue(body().contains("https://maps.google.com/?q=10.5,76.2"))
        assertEquals("5550100100",sms.lastSentMultipartTextMessageParams.destinationAddress)
        val first=sms.lastSentMultipartTextMessageParams
        shadowOf(location).simulateLocation(fix(0)); advance(15)
        assertSame(first,sms.lastSentMultipartTextMessageParams)
    }
    @Test fun lockedScreenWithNoEngineDispatchesOnce() {
        shadowOf(app.getSystemService(android.app.KeyguardManager::class.java)).setKeyguardLocked(true)
        service.possibleDrop()
        service.possibleDrop()
        advance(12)
        val submitted = sms.lastSentMultipartTextMessageParams
        assertNotNull(submitted)
        advance(30)
        assertSame(submitted, sms.lastSentMultipartTextMessageParams)
    }
    @Test fun recentCachedFixIsLabelled() {
        shadowOf(location).setLastKnownLocation(LocationManager.GPS_PROVIDER,fix(60000))
        alert(); advance(9)
        assertTrue(body().contains("Last known location"))
    }
    @Test fun noLocationPermissionStillSubmits() {
        shadowOf(app).denyPermissions(Manifest.permission.ACCESS_FINE_LOCATION)
        alert(); advance(9)
        assertTrue(body().contains("Location unavailable"))
    }
    @Test fun staleLocationIsExcluded() {
        shadowOf(location).setLastKnownLocation(LocationManager.GPS_PROVIDER,fix(400000))
        alert(); advance(9)
        assertFalse(body().contains("maps.google"))
    }
    @Test fun cancelFromNotificationPreventsSms() {
        service.possibleDrop()
        service.onStartCommand(Intent().setAction("cancel").putExtra("event",FallMonitorService.pending(app)),0,2)
        advance(20); assertNull(sms.lastSentMultipartTextMessageParams)
    }
    @Test fun foregroundCancellationClaimsSameEvent() {
        service.possibleDrop()
        assertTrue(FallMonitorService.claim(app,FallMonitorService.pending(app)))
        advance(20); assertNull(sms.lastSentMultipartTextMessageParams)
    }
    @Test fun safeModeBlocksTransport() { setting("fallTestMode",true); alert(); advance(10); assertNull(sms.lastSentMultipartTextMessageParams) }
    @Test fun autoOffBlocksTransport() { setting("fallAutoSos",false); alert(); advance(10); assertNull(sms.lastSentMultipartTextMessageParams) }
    @Test fun missingSmsPermission() {
        shadowOf(app).denyPermissions(Manifest.permission.SEND_SMS); alert()
        assertTrue(state.getString("result","")!!.contains("permission unavailable"))
    }
    @Test fun missingContact() {
        prefs.edit().remove("flutter.emergency_contacts").commit(); alert()
        assertTrue(state.getString("result","")!!.contains("No valid emergency contact"))
    }
    private fun carrierReceipt(code: Int) {
        val action = "com.example.visionpath.TEST_SMS_RECEIPT"
        val receiver = FallSmsReceipt()
        app.registerReceiver(receiver, android.content.IntentFilter(action))
        val receipt = Intent(action).setPackage(app.packageName)
            .putExtra("event", state.getLong("receiptEvent", 0)).putExtra("kind", "sent")
            .putExtra("part", 0).putExtra("count", 1)
        app.sendOrderedBroadcast(receipt, null, null, null, code, null, null)
        advance(1)
        app.unregisterReceiver(receiver)
    }
    @Test fun successfulCarrierSubmissionDoesNotReportDelivery() {
        alert(); advance(9)
        carrierReceipt(android.app.Activity.RESULT_OK)
        assertEquals("Emergency SMS sent. Delivery unconfirmed.", state.getString("result", ""))
    }
    @Test fun radioFailureIsReportedAndDoesNotRetry() {
        alert(); advance(9)
        val submitted = sms.lastSentMultipartTextMessageParams
        carrierReceipt(SmsManager.RESULT_ERROR_RADIO_OFF)
        assertTrue(state.getString("result", "")!!.contains("confirmation failed"))
        assertSame(submitted, sms.lastSentMultipartTextMessageParams)
    }
    @Test fun disablingAutomaticDuringLocationLookupSuppressesSubmission() {
        alert()
        setting("fallAutoSos", false)
        advance(10)
        assertNull(sms.lastSentMultipartTextMessageParams)
    }
    @Test fun missingSimReportsFailure() {
        ShadowSubscriptionManager.setDefaultSmsSubscriptionId(-1); alert(); advance(9)
        assertTrue(state.getString("result","")!!.contains("default SMS SIM"))
    }
}
