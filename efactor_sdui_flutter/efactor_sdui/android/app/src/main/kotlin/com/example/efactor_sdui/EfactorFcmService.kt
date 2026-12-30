package com.example.efactor_sdui

import com.google.firebase.messaging.RemoteMessage
import io.flutter.plugins.firebase.messaging.FlutterFirebaseMessagingService

/**
 * Replaces the firebase_messaging plugin's push service (AndroidManifest:
 * tools:node="remove" on the plugin's, this one registered instead). Call ring
 * pushes are rung natively first ([NativeCallRing.onPush]) so the phone rings
 * even before Flutter starts; then every push, calls included, goes to the
 * plugin exactly as before (token refresh, Dart background / foreground
 * handlers).
 */
class EfactorFcmService : FlutterFirebaseMessagingService() {
    override fun onMessageReceived(remoteMessage: RemoteMessage) {
        NativeCallRing.onPush(applicationContext, remoteMessage.data)
        NativeHuddleRing.onPush(applicationContext, remoteMessage.data, remoteMessage.sentTime)
        super.onMessageReceived(remoteMessage)
    }
}
