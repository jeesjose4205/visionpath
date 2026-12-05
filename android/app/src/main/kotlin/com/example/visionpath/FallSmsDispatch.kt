package com.example.visionpath

import android.Manifest
import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.location.*
import android.net.Uri
import android.os.*
import android.telephony.SmsManager
import android.telephony.SubscriptionManager
import org.json.JSONArray
import org.json.JSONObject

internal class FallSmsDispatch(private val context: Context) {
    private val state = context.getSharedPreferences("motion", Context.MODE_PRIVATE)
    private val settings = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
    fun permission(name: String) = context.checkSelfPermission(name) == PackageManager.PERMISSION_GRANTED
    fun locationAllowed() = permission(Manifest.permission.ACCESS_FINE_LOCATION) || permission(Manifest.permission.ACCESS_COARSE_LOCATION)
    fun autoAllowed() = listOf("fallEnabled", "backgroundFall", "fallAutoSos").all {
        settings.getBoolean("flutter.setting.$it", false)
    } && !settings.getBoolean("flutter.setting.fallTestMode", false)
    fun contact(): String? = runCatching {
        val list = settings.getString("flutter.emergency_contacts", "")!!.substringAfter("VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIGxpc3Qu!", "")
        val raw = JSONObject(JSONArray(list).getString(0)).getString("phone")
        android.telephony.PhoneNumberUtils.stripSeparators(raw).takeIf { it.matches(Regex("\\+?[0-9]{7,15}")) }
    }.getOrNull()
    fun details(): String = listOf(
        if (contact() == null) "Emergency contact missing" else "Emergency contact registered",
        if (permission(Manifest.permission.SEND_SMS)) "SMS permission granted" else "SMS permission missing",
        if (locationAllowed()) "Location permission granted" else "Location permission missing",
        state.getString("result", "No emergency message yet")
    ).joinToString("\n")

    private val handler = Handler(Looper.getMainLooper())
    private var cancelFix: (() -> Unit)? = null
    fun stop() {
        if (cancelFix == null) return
        cancelFix?.invoke()
        report(0, "Monitoring interrupted during location acquisition. No SMS sent.")
    }

    fun locate(callback: (String?) -> Unit) {
        if (!locationAllowed()) { callback(null); return }
        val manager = context.getSystemService(LocationManager::class.java)
        val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER).filter {
            runCatching { manager.isProviderEnabled(it) }.getOrDefault(false)
        }
        fun age(l: Location) = (SystemClock.elapsedRealtimeNanos() - l.elapsedRealtimeNanos) / 1_000_000L
        fun usable(l: Location) = age(l) in 0..300000 && l.hasAccuracy() && l.accuracy <= 1500 && l.latitude.isFinite() && l.longitude.isFinite()
        val cached = providers.mapNotNull { runCatching { manager.getLastKnownLocation(it) }.getOrNull() }
            .filter(::usable).maxByOrNull { it.elapsedRealtimeNanos }
        fun describe(l: Location, kind: String) = "$kind location: ${l.latitude}, ${l.longitude} (accuracy ${l.accuracy.toInt()} m, age ${age(l)/1000} s).\nhttps://maps.google.com/?q=${l.latitude},${l.longitude}"
        var finished = false
        lateinit var listener: LocationListener
        lateinit var timeout: Runnable
        fun finish(fix: Location?) {
            if (finished) return
            finished = true
            handler.removeCallbacks(timeout)
            runCatching { manager.removeUpdates(listener) }
            cancelFix = null
            callback(fix?.let { describe(it,"Current") } ?: cached?.takeIf(::usable)?.let { describe(it,"Last known") })
        }
        listener = object: LocationListener {
            override fun onLocationChanged(location: Location) { if (usable(location) && age(location) <= 30000) finish(location) }
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
            @Deprecated("legacy callback") override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
        }
        timeout = Runnable { finish(null) }
        cancelFix = { finished = true; handler.removeCallbacks(timeout); runCatching { manager.removeUpdates(listener) }; cancelFix = null }
        handler.postDelayed(timeout, 8000)
        val registered = providers.map { runCatching { manager.requestLocationUpdates(it, 0L, 0f, listener, Looper.getMainLooper()) }.isSuccess }
        if (registered.none { it }) finish(null)
    }

    fun send(id: Long, number: String, text: String) {
        val sub = SubscriptionManager.getDefaultSmsSubscriptionId()
        require(sub >= 0 && sub != Int.MAX_VALUE) { "Set a default SMS SIM in Android settings." }
        @Suppress("DEPRECATION")
        val manager = SmsManager.getSmsManagerForSubscriptionId(sub)
        val parts = manager.divideMessage(text)
        fun callbacks(kind: String) = ArrayList(parts.indices.map { part ->
            val intent = Intent(context, FallSmsReceipt::class.java)
                .setData(Uri.parse("visionpath:receipt/$id/$kind/$part"))
                .putExtra("event",id).putExtra("kind",kind).putExtra("part",part).putExtra("count",parts.size)
            PendingIntent.getBroadcast(context,0,intent,(if (kind == "delivered" && Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else if (kind == "sent") PendingIntent.FLAG_IMMUTABLE else 0) or PendingIntent.FLAG_ONE_SHOT)
        })
        state.edit().putLong("receiptEvent",id).remove("sent").remove("delivered").remove("failed").commit()
        report(id, "SMS submitted. Waiting for carrier confirmation.")
        manager.sendMultipartTextMessage(number,null,parts,callbacks("sent"),callbacks("delivered"))
    }

    fun report(id: Long, text: String) {
        state.edit().putString("result",text).apply()
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context,FallMonitorService.ALERT)
            else @Suppress("DEPRECATION") Notification.Builder(context)
        val open = PendingIntent.getActivity(context,0,Intent(context,MainActivity::class.java),PendingIntent.FLAG_IMMUTABLE)
        builder.setSmallIcon(android.R.drawable.ic_dialog_alert).setContentTitle("VisionPath emergency update")
            .setContentText(text).setStyle(Notification.BigTextStyle().bigText(text)).setContentIntent(open).setAutoCancel(true)
        contact()?.let {
            val dial = PendingIntent.getActivity(context,1,Intent(Intent.ACTION_DIAL,Uri.fromParts("tel",it,null)),PendingIntent.FLAG_IMMUTABLE)
            builder.addAction(android.R.drawable.ic_menu_call,"Call contact",dial)
        }
        runCatching { context.getSystemService(NotificationManager::class.java).notify(9123,builder.build()) }
    }
}

class FallSmsReceipt: BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val prefs = context.getSharedPreferences("motion",Context.MODE_PRIVATE)
        val id = intent.getLongExtra("event",0)
        if (id == 0L || prefs.getLong("receiptEvent",0) != id || prefs.getBoolean("failed",false)) return
        val dispatch = FallSmsDispatch(context)
        val kind = intent.getStringExtra("kind") ?: return
        if (resultCode != Activity.RESULT_OK) {
            prefs.edit().putBoolean("failed",true).apply()
            dispatch.report(id, "Carrier $kind confirmation failed (code $resultCode). Check signal and SIM.")
            return
        }
        if (kind == "delivered") {
            val pdu = intent.getByteArrayExtra("pdu") ?: return
            val message = runCatching { android.telephony.SmsMessage.createFromPdu(pdu,intent.getStringExtra("format") ?: "3gpp") }.getOrNull() ?: return
            if (message.status !in 0..31) {
                dispatch.report(id,"Carrier delivery unconfirmed (status ${message.status}).")
                return
            }
        }
        val seen = prefs.getStringSet(kind,emptySet())!!.toMutableSet()
        seen.add(intent.getIntExtra("part",-1).toString())
        prefs.edit().putStringSet(kind,seen).apply()
        val count = intent.getIntExtra("count",1)
        if (seen.size == count) {
            val delivered = prefs.getStringSet("delivered",emptySet())!!.size == count
            dispatch.report(id, if (delivered) "Emergency SMS delivered to the contact's device." else "Emergency SMS sent. Delivery unconfirmed.")
        }
    }
}
