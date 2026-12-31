package com.example.efactor_sdui

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.hardware.fingerprint.FingerprintManager
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.UserNotAuthenticatedException
import android.util.Base64
import android.util.Log
import androidx.annotation.RequiresApi
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import java.security.SecureRandom
import java.util.Arrays
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Circle Connect App lock + Locked chats (`window.CircleConnectLock`), Android
 * side. Flutter side: lib/services/circle_connect_lock_service.dart.
 *
 * Uses only Android's own APIs, so MainActivity stays a FlutterActivity and
 * the app themes are unchanged:
 * - Android 9+: the system fingerprint / face dialog (android.hardware.biometrics).
 * - Android 7-8: the system screen-lock check (KeyguardManager), Locked chats
 *   only; App lock reports `unavailable` (the page uses its PIN).
 *
 * Locked chats key: 32 random bytes per account, encrypted with an AES key in
 * the Android Keystore that needs the person to unlock:
 * - Android 11+: the Keystore key opens only for the one prompt just answered
 *   (fingerprint, face with strong security, or phone passcode).
 * - Android 7-10: the Keystore key opens for 10 s after an unlock (the
 *   platform does not allow the passcode with a per-prompt key there).
 * Only the encrypted key is stored (private app storage; app backup is off).
 * The key is never logged.
 *
 * Errors use the page's codes: cancelled | failed | locked_out | unavailable.
 */
class CircleConnectLockBridge(private val activity: Activity) {
    companion object {
        const val CHANNEL = "tech.efactor/cc_lock"
        const val REQUEST_CODE_CONFIRM_CREDENTIAL = 9923
        private const val TAG = "CCLock"
        private const val PREFS = "cc_lock_keys"
        private const val ALIAS_PREFIX = "cc_lock_"
        private const val KEY_BYTES = 32
        private const val UNLOCK_WINDOW_SECONDS = 10
        private const val GCM_TAG_BITS = 128
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val USE_PASSCODE = "Use passcode"
        private const val DEFAULT_KEY_TITLE = "Unlock Locked chats"
        private const val DEFAULT_CONFIRM_TITLE = "Unlock Circle Connect"
        private const val DEFAULT_USE_PIN = "Use PIN"
    }

    private class LockError(val code: String) : Exception(code)

    /** One prompt at a time. */
    private var busy = false
    private var cancelSignal: CancellationSignal? = null
    private var pendingCredential: ((Boolean) -> Unit)? = null

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> result.success(isAvailable())
                    "getKey" -> exclusive(result) { done ->
                        getKey(
                            call.argument<String>("name") ?: "",
                            (call.argument<String>("title") ?: "").ifBlank { DEFAULT_KEY_TITLE },
                            done,
                        )
                    }
                    "confirm" -> exclusive(result) { done ->
                        confirm(
                            (call.argument<String>("title") ?: "").ifBlank { DEFAULT_CONFIRM_TITLE },
                            (call.argument<String>("cancelLabel") ?: "").ifBlank { DEFAULT_USE_PIN },
                            done,
                        )
                    }
                    "deleteKey" -> {
                        deleteKey(call.argument<String>("name") ?: "")
                        result.success(true)
                    }
                    "deleteAll" -> {
                        deleteAll()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** Result of the Android 7-10 screen-lock check (MainActivity forwards it). */
    fun handleActivityResult(requestCode: Int, resultCode: Int): Boolean {
        if (requestCode != REQUEST_CODE_CONFIRM_CREDENTIAL) return false
        val callback = pendingCredential
        pendingCredential = null
        try {
            Log.i(TAG, "screen-lock check: ${if (resultCode == Activity.RESULT_OK) "ok" else "closed"}")
        callback?.invoke(resultCode == Activity.RESULT_OK)
        } catch (e: Exception) {
            // Never let a lock error reach MainActivity.onActivityResult.
            Log.w(TAG, "after screen-lock check: ${e.javaClass.simpleName}")
        }
        return true
    }

    // ---------------------------------------------------------------- calls

    private fun exclusive(
        result: MethodChannel.Result,
        body: (done: (Any?, String?) -> Unit) -> Unit,
    ) {
        if (busy) {
            result.error("failed", null, null)
            return
        }
        busy = true
        var answered = false
        val done: (Any?, String?) -> Unit = { value, error ->
            if (!answered) {
                answered = true
                busy = false
                cancelSignal = null
                if (error != null) result.error(error, null, null) else result.success(value)
            }
        }
        try {
            body(done)
        } catch (e: LockError) {
            done(null, e.code)
        } catch (e: Exception) {
            Log.w(TAG, "call failed: ${e.javaClass.simpleName}")
            done(null, "failed")
        }
    }

    private fun keyguard(): KeyguardManager? =
        activity.getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager

    /** The phone has a screen lock (PIN, pattern, password, with or without biometrics). */
    private fun deviceSecure(): Boolean = keyguard()?.isDeviceSecure == true

    /**
     * A strong biometric (in practice the fingerprint) is enrolled and usable
     * for App lock. Circle Connect team: fingerprint only on Android; the
     * simple camera face unlock (weak / convenience class) is left out.
     */
    private fun biometricReady(): Boolean {
        return try {
            when {
                Build.VERSION.SDK_INT >= Build.VERSION_CODES.R -> {
                    val bm = activity.getSystemService(BiometricManager::class.java)
                    bm?.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) ==
                        BiometricManager.BIOMETRIC_SUCCESS
                }
                Build.VERSION.SDK_INT == Build.VERSION_CODES.Q -> {
                    val bm = activity.getSystemService(BiometricManager::class.java)
                    @Suppress("DEPRECATION")
                    bm?.canAuthenticate() == BiometricManager.BIOMETRIC_SUCCESS
                }
                Build.VERSION.SDK_INT == Build.VERSION_CODES.P -> fingerprintEnrolledApi28()
                else -> false
            }
        } catch (_: Exception) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun fingerprintEnrolledApi28(): Boolean {
        if (!activity.packageManager.hasSystemFeature(PackageManager.FEATURE_FINGERPRINT)) {
            return false
        }
        return try {
            val fm = activity.getSystemService(FingerprintManager::class.java)
            fm != null && fm.isHardwareDetected && fm.hasEnrolledFingerprints()
        } catch (_: SecurityException) {
            // No permission to ask: the prompt itself reports "no fingerprints".
            true
        }
    }

    private fun isAvailable(): Map<String, Any> {
        if (!deviceSecure()) {
            return mapOf("available" to false, "biometric" to false, "reason" to "no_screen_lock")
        }
        return mapOf("available" to true, "biometric" to biometricReady())
    }

    // -------------------------------------------------------------- App lock

    private fun confirm(title: String, cancelLabel: String, done: (Any?, String?) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P || !biometricReady()) {
            throw LockError("unavailable")
        }
        showPrompt(
            title = title,
            negativeLabel = cancelLabel,
            onNegative = { done(null, "cancelled") },
            cipher = null,
            authenticators = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                BiometricManager.Authenticators.BIOMETRIC_STRONG
            } else {
                null
            },
            allowCredentialApi29 = false,
            onSuccess = { done(mapOf("success" to true), null) },
            onError = { code -> done(null, code) },
        )
    }

    // ---------------------------------------------------------- Locked chats

    private fun getKey(name: String, title: String, done: (Any?, String?) -> Unit) {
        if (!name.startsWith(ALIAS_PREFIX)) throw LockError("failed")
        if (!deviceSecure()) throw LockError("unavailable")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            getKeyPerPrompt(name, title, done)
        } else {
            getKeyTimeBound(name, title, done)
        }
    }

    /** Android 11+: the Keystore key works only inside this prompt. */
    @RequiresApi(Build.VERSION_CODES.R)
    private fun getKeyPerPrompt(name: String, title: String, done: (Any?, String?) -> Unit) {
        val strongOrPasscode = BiometricManager.Authenticators.BIOMETRIC_STRONG or
            BiometricManager.Authenticators.DEVICE_CREDENTIAL
        val stored = readStored(name)
        val existing = stored?.let { secretKey(name) }
        if (stored != null && existing != null) {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            val opened = try {
                cipher.init(Cipher.DECRYPT_MODE, existing, GCMParameterSpec(GCM_TAG_BITS, stored.first))
                true
            } catch (_: KeyPermanentlyInvalidatedException) {
                false // screen lock was removed / changed: the key can't open any more
            } catch (_: Exception) {
                false
            }
            if (opened) {
                showPrompt(
                    title = title, negativeLabel = null, onNegative = {},
                    cipher = cipher, authenticators = strongOrPasscode,
                    allowCredentialApi29 = false,
                    onSuccess = { authed ->
                        val key = decryptOrNull(authed ?: cipher, stored.second)
                        if (key != null) {
                            done(mapOf("key" to key, "created" to false), null)
                        } else {
                            forget(name)
                            createPerPrompt(name, title, strongOrPasscode, done)
                        }
                    },
                    onError = { code -> done(null, code) },
                )
                return
            }
        }
        forget(name)
        createPerPrompt(name, title, strongOrPasscode, done)
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private fun createPerPrompt(
        name: String,
        title: String,
        authenticators: Int,
        done: (Any?, String?) -> Unit,
    ) {
        val secret = createSecretKey(name)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secret)
        showPrompt(
            title = title, negativeLabel = null, onNegative = {},
            cipher = cipher, authenticators = authenticators,
            allowCredentialApi29 = false,
            onSuccess = { authed ->
                val key = encryptNewKey(name, authed ?: cipher)
                if (key != null) {
                    done(mapOf("key" to key, "created" to true), null)
                } else {
                    forget(name)
                    done(null, "failed")
                }
            },
            onError = { code ->
                forget(name)
                done(null, code)
            },
        )
    }

    /** Android 7-10: unlock first, then use the Keystore key within 10 s. */
    private fun getKeyTimeBound(name: String, title: String, done: (Any?, String?) -> Unit) {
        unlockTimeBound(title, done) {
            withTimeBoundKey(name, title, done, retried = false)
        }
    }

    private fun withTimeBoundKey(
        name: String,
        title: String,
        done: (Any?, String?) -> Unit,
        retried: Boolean,
    ) {
        try {
            val stored = readStored(name)
            val existing = stored?.let { secretKey(name) }
            if (stored != null && existing != null) {
                try {
                    val cipher = Cipher.getInstance(TRANSFORMATION)
                    cipher.init(Cipher.DECRYPT_MODE, existing, GCMParameterSpec(GCM_TAG_BITS, stored.first))
                    val key = decryptOrNull(cipher, stored.second)
                    if (key != null) {
                        done(mapOf("key" to key, "created" to false), null)
                        return
                    }
                } catch (e: UserNotAuthenticatedException) {
                    throw e
                } catch (_: Exception) {
                    // Unreadable (screen lock removed / changed): make a new key.
                }
            }
            forget(name)
            val secret = createSecretKey(name)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.ENCRYPT_MODE, secret)
            val key = encryptNewKey(name, cipher)
            if (key != null) {
                done(mapOf("key" to key, "created" to true), null)
            } else {
                forget(name)
                done(null, "failed")
            }
        } catch (_: UserNotAuthenticatedException) {
            // The unlock did not count for the Keystore (e.g. a face unlock
            // with weak security): ask for the phone passcode once.
            if (retried) {
                done(null, "failed")
                return
            }
            confirmDeviceCredential(title) { ok ->
                if (ok) withTimeBoundKey(name, title, done, retried = true)
                else done(null, "cancelled")
            }
        } catch (e: Exception) {
            Log.w(TAG, "time-bound key: ${e.javaClass.simpleName}")
            done(null, "failed")
        }
    }

    /**
     * Android 10: fingerprint / face / passcode in one system dialog.
     * Android 9: fingerprint dialog with "Use passcode", or the screen-lock
     * check when no fingerprint is enrolled. Android 7-8: the screen-lock check.
     */
    private fun unlockTimeBound(title: String, done: (Any?, String?) -> Unit, then: () -> Unit) {
        when {
            Build.VERSION.SDK_INT == Build.VERSION_CODES.Q -> showPrompt(
                title = title, negativeLabel = null, onNegative = {},
                cipher = null, authenticators = null,
                allowCredentialApi29 = true,
                onSuccess = { then() },
                onError = { code -> done(null, code) },
            )
            Build.VERSION.SDK_INT == Build.VERSION_CODES.P && biometricReady() -> showPrompt(
                title = title, negativeLabel = USE_PASSCODE,
                onNegative = {
                    confirmDeviceCredential(title) { ok ->
                        if (ok) then() else done(null, "cancelled")
                    }
                },
                cipher = null, authenticators = null,
                allowCredentialApi29 = false,
                onSuccess = { then() },
                onError = { code -> done(null, code) },
            )
            else -> confirmDeviceCredential(title) { ok ->
                if (ok) then() else done(null, "cancelled")
            }
        }
    }

    // --------------------------------------------------------------- prompts

    @Suppress("DEPRECATION")
    private fun confirmDeviceCredential(title: String, callback: (Boolean) -> Unit) {
        val intent: Intent? = keyguard()?.createConfirmDeviceCredentialIntent(title, null)
        if (intent == null) {
            callback(false)
            return
        }
        pendingCredential = callback
        // NO_USER_ACTION: opening the check is not "the user left the app",
        // so it never starts the small call window (onUserLeaveHint).
        intent.addFlags(Intent.FLAG_ACTIVITY_NO_USER_ACTION)
        try {
            activity.startActivityForResult(intent, REQUEST_CODE_CONFIRM_CREDENTIAL)
        } catch (e: Exception) {
            pendingCredential = null
            Log.w(TAG, "screen-lock check not opened: ${e.javaClass.simpleName}")
            callback(false)
        }
    }

    private fun showPrompt(
        title: String,
        negativeLabel: String?,
        onNegative: () -> Unit,
        cipher: Cipher?,
        authenticators: Int?,
        allowCredentialApi29: Boolean,
        onSuccess: (Cipher?) -> Unit,
        onError: (String) -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) throw LockError("unavailable")
        val executor = activity.mainExecutor
        val builder = BiometricPrompt.Builder(activity).setTitle(title)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && authenticators != null) {
            builder.setAllowedAuthenticators(authenticators)
        } else if (Build.VERSION.SDK_INT == Build.VERSION_CODES.Q && allowCredentialApi29) {
            @Suppress("DEPRECATION")
            builder.setDeviceCredentialAllowed(true)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            builder.setConfirmationRequired(false)
        }
        if (negativeLabel != null) {
            builder.setNegativeButton(negativeLabel, executor) { _, _ ->
                try {
                    onNegative()
                } catch (e: Exception) {
                    Log.w(TAG, "negative button: ${e.javaClass.simpleName}")
                    onError("failed")
                }
            }
        }
        val prompt = builder.build()
        val signal = CancellationSignal()
        cancelSignal = signal
        val callback = object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                try {
                    onSuccess(result.cryptoObject?.cipher)
                } catch (e: Exception) {
                    Log.w(TAG, "after prompt: ${e.javaClass.simpleName}")
                    onError("failed")
                }
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                val code = errorCodeFor(errorCode)
                // Android's reason number only (e.g. 10 = closed by the user,
                // 5 = closed by the system), never any key material.
                Log.i(TAG, "prompt closed: android code $errorCode -> $code")
                onError(code)
            }
            // onAuthenticationFailed: one non-matching try; the dialog stays open.
        }
        if (cipher != null) {
            prompt.authenticate(BiometricPrompt.CryptoObject(cipher), signal, executor, callback)
        } else {
            prompt.authenticate(signal, executor, callback)
        }
    }

    private fun errorCodeFor(errorCode: Int): String = when (errorCode) {
        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
        BiometricPrompt.BIOMETRIC_ERROR_CANCELED -> "cancelled"
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT -> "locked_out"
        BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE,
        BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT,
        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS,
        BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL -> "unavailable"
        else -> "failed"
    }

    // ------------------------------------------------------------ key store

    private fun keyStore(): KeyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }

    private fun secretKey(alias: String): SecretKey? = try {
        keyStore().getKey(alias, null) as? SecretKey
    } catch (_: Exception) {
        null
    }

    private fun createSecretKey(alias: String): SecretKey {
        val spec = KeyGenParameterSpec.Builder(
            alias,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setUserAuthenticationRequired(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            spec.setUserAuthenticationParameters(
                0,
                KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL,
            )
        } else {
            @Suppress("DEPRECATION")
            spec.setUserAuthenticationValidityDurationSeconds(UNLOCK_WINDOW_SECONDS)
        }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(spec.build())
        return generator.generateKey()
    }

    private fun prefs() = activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /** (iv, ciphertext) of the stored key, or null. */
    private fun readStored(name: String): Pair<ByteArray, ByteArray>? {
        val encoded = prefs().getString(name, null) ?: return null
        return try {
            val raw = Base64.decode(encoded, Base64.NO_WRAP)
            val ivLength = raw[0].toInt()
            if (ivLength <= 0 || raw.size <= 1 + ivLength) return null
            Pair(raw.copyOfRange(1, 1 + ivLength), raw.copyOfRange(1 + ivLength, raw.size))
        } catch (_: Exception) {
            null
        }
    }

    private fun decryptOrNull(cipher: Cipher, ciphertext: ByteArray): String? {
        return try {
            val plain = cipher.doFinal(ciphertext)
            try {
                if (plain.size == KEY_BYTES) Base64.encodeToString(plain, Base64.NO_WRAP) else null
            } finally {
                Arrays.fill(plain, 0)
            }
        } catch (e: UserNotAuthenticatedException) {
            throw e
        } catch (_: Exception) {
            null
        }
    }

    /** New random key, encrypted and stored; returns it, or null on failure. */
    private fun encryptNewKey(name: String, cipher: Cipher): String? {
        val plain = ByteArray(KEY_BYTES).also { SecureRandom().nextBytes(it) }
        return try {
            val ciphertext = cipher.doFinal(plain)
            val iv = cipher.iv
            val raw = ByteArray(1 + iv.size + ciphertext.size)
            raw[0] = iv.size.toByte()
            System.arraycopy(iv, 0, raw, 1, iv.size)
            System.arraycopy(ciphertext, 0, raw, 1 + iv.size, ciphertext.size)
            if (!prefs().edit().putString(name, Base64.encodeToString(raw, Base64.NO_WRAP)).commit()) {
                return null
            }
            Base64.encodeToString(plain, Base64.NO_WRAP)
        } catch (e: UserNotAuthenticatedException) {
            throw e
        } catch (_: Exception) {
            null
        } finally {
            Arrays.fill(plain, 0)
        }
    }

    private fun forget(name: String) {
        try {
            keyStore().deleteEntry(name)
        } catch (_: Exception) {
        }
        prefs().edit().remove(name).commit()
    }

    private fun deleteKey(name: String) {
        if (name.startsWith(ALIAS_PREFIX)) forget(name)
    }

    /** Logout / new install: every Locked chats key this app stored. */
    private fun deleteAll() {
        try {
            val store = keyStore()
            for (alias in store.aliases().toList()) {
                if (alias.startsWith(ALIAS_PREFIX)) store.deleteEntry(alias)
            }
        } catch (_: Exception) {
        }
        prefs().edit().clear().commit()
    }
}
