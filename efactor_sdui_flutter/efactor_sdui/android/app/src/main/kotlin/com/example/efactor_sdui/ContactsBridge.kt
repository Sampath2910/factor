package com.example.efactor_sdui

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.ContactsContract
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Names from the phone's contacts for Circle Connect (No. 5). Flutter side:
 * lib/services/circle_connect_contacts_service.dart.
 *
 * - READ_CONTACTS only (never write); asked only when the page calls request().
 * - getPage: name + phone numbers only, off the main thread. The order is kept
 *   in memory while the page reads all pages, then dropped (never saved).
 * - Contact changes -> "contactsChanged" to Dart (it limits it to every 30 s).
 * - Never logs names or numbers.
 */
class ContactsBridge(private val activity: Activity) {
    companion object {
        const val CHANNEL = "tech.efactor/cc_contacts"
        const val REQUEST_CODE_CONTACTS = 9925
        private const val TAG = "CCContacts"
        private const val PREFS = "cc_contacts_state"
        private const val KEY_ASKED = "asked"
        private const val SNAPSHOT_MS = 2 * 60 * 1000L
    }

    private data class Contact(val name: String, val phones: List<String>)

    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var channel: MethodChannel? = null
    private var pendingRequest: MethodChannel.Result? = null
    @Volatile private var snapshot: List<Contact>? = null
    @Volatile private var snapshotAt = 0L
    private var observerRegistered = false

    private val observer = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) {
            snapshot = null
            channel?.invokeMethod("contactsChanged", null)
        }
    }

    fun register(engine: FlutterEngine) {
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "status" -> result.success(status())
                    "request" -> request(result)
                    "getPage" -> getPage(
                        call.argument<Number>("offset")?.toInt() ?: 0,
                        call.argument<Number>("limit")?.toInt() ?: 500,
                        result,
                    )
                    "openSettings" -> {
                        openSettings()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        if (granted()) registerObserver()
    }

    private fun granted(): Boolean = ContextCompat.checkSelfPermission(
        activity, Manifest.permission.READ_CONTACTS,
    ) == PackageManager.PERMISSION_GRANTED

    private fun prefs() = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun status(): String = when {
        granted() -> "granted"
        !prefs().getBoolean(KEY_ASKED, false) -> "not_asked"
        else -> "denied"
    }

    private fun request(result: MethodChannel.Result) {
        if (granted()) {
            result.success("granted")
            return
        }
        val asked = prefs().getBoolean(KEY_ASKED, false)
        // "Don't ask again": Android won't show the question, answer at once.
        if (asked && !ActivityCompat.shouldShowRequestPermissionRationale(
                activity, Manifest.permission.READ_CONTACTS,
            )
        ) {
            result.success("denied")
            return
        }
        if (pendingRequest != null) {
            result.success(status())
            return
        }
        pendingRequest = result
        prefs().edit().putBoolean(KEY_ASKED, true).apply()
        ActivityCompat.requestPermissions(
            activity, arrayOf(Manifest.permission.READ_CONTACTS), REQUEST_CODE_CONTACTS,
        )
    }

    /** MainActivity forwards the permission answer here. */
    fun handlePermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQUEST_CODE_CONTACTS) return false
        val ok = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (ok) registerObserver()
        pendingRequest?.success(if (ok) "granted" else "denied")
        pendingRequest = null
        channel?.invokeMethod("contactsChanged", null)
        return true
    }

    private fun registerObserver() {
        if (observerRegistered) return
        try {
            activity.contentResolver.registerContentObserver(
                ContactsContract.Contacts.CONTENT_URI, true, observer,
            )
            observerRegistered = true
        } catch (_: Exception) {}
    }

    private fun getPage(offset: Int, limit: Int, result: MethodChannel.Result) {
        if (!granted()) {
            snapshot = null
            result.success(mapOf("error" to "denied"))
            return
        }
        worker.execute {
            try {
                val now = System.currentTimeMillis()
                var list = snapshot
                // A read from the start, or an old snapshot: read again.
                if (list == null || offset == 0 || now - snapshotAt > SNAPSHOT_MS) {
                    list = readAll()
                    snapshot = list
                    snapshotAt = now
                }
                val from = offset.coerceIn(0, list.size)
                val to = (from + limit).coerceAtMost(list.size)
                val page = list.subList(from, to).map {
                    mapOf("name" to it.name, "phones" to it.phones)
                }
                if (to >= list.size) snapshot = null // read finished: drop it
                main.post { result.success(mapOf("total" to list.size, "contacts" to page)) }
            } catch (e: Exception) {
                Log.w(TAG, "read failed: ${e.javaClass.simpleName}")
                main.post { result.success(mapOf("error" to "failed")) }
            }
        }
    }

    /** All contacts that have a name and a number, in a stable order. */
    private fun readAll(): List<Contact> {
        val byId = LinkedHashMap<Long, Pair<String, MutableList<String>>>()
        val uri: Uri = ContactsContract.CommonDataKinds.Phone.CONTENT_URI
        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
        )
        val sort = "${ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME_PRIMARY} COLLATE NOCASE ASC, " +
            "${ContactsContract.CommonDataKinds.Phone.CONTACT_ID} ASC"
        activity.contentResolver.query(uri, projection, null, null, sort)?.use { c ->
            val idCol = c.getColumnIndex(projection[0])
            val nameCol = c.getColumnIndex(projection[1])
            val numCol = c.getColumnIndex(projection[2])
            while (c.moveToNext()) {
                val id = c.getLong(idCol)
                val name = c.getString(nameCol)?.trim().orEmpty()
                val number = c.getString(numCol)?.trim().orEmpty()
                if (name.isEmpty() || number.isEmpty()) continue
                val entry = byId.getOrPut(id) { Pair(name, mutableListOf()) }
                if (!entry.second.contains(number)) entry.second.add(number)
            }
        }
        return byId.values.map { Contact(it.first, it.second) }
    }

    private fun openSettings() {
        try {
            activity.startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                    .setData(Uri.parse("package:${activity.packageName}")),
            )
        } catch (_: Exception) {}
    }
}
