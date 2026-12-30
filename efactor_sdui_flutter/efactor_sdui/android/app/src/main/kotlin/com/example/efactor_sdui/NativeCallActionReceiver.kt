package com.example.efactor_sdui

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * Decline on the native ring notification. Handled without starting Flutter:
 * the ring is removed at once, the call is recorded as finished (so no later
 * push rings it again), and `decline` is posted with the call's action token.
 */
class NativeCallActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == NativeHuddleRing.ACTION_DECLINE) {
            // Huddle Decline: only removes the ring (no server state).
            val tag = intent.getStringExtra(NativeHuddleRing.EXTRA_TAG) ?: ""
            NativeHuddleRing.cancel(context, tag)
            Log.i(NativeCallRing.TAG, "huddle declined from notification tag=$tag")
            return
        }
        if (intent.action != NativeCallRing.ACTION_DECLINE) return
        val data = NativeCallRing.payloadMap(intent.getStringExtra(NativeCallRing.EXTRA_PAYLOAD))
        val callId = NativeCallRing.callIdOf(data)
        NativeCallRing.cancel(context, callId)
        NativeCallRing.markCallFinished(context, callId)
        Log.i(NativeCallRing.TAG, "declined from notification call=$callId")

        // App running: Dart declines (it also tells an open Circle Connect page
        // and posts the decline itself).
        if (MainActivity.forwardCallActionToDart("decline", intent.getStringExtra(NativeCallRing.EXTRA_PAYLOAD))) {
            Log.i(NativeCallRing.TAG, "decline handed to Flutter call=$callId")
            return
        }

        val token = listOf("action_token", "actionToken", "call_token", "token")
            .firstNotNullOfOrNull { data[it]?.trim()?.ifEmpty { null } } ?: ""
        if (token.isEmpty()) {
            Log.w(NativeCallRing.TAG, "decline: no action token, call will time out on the server")
            return
        }
        val roomUrl = listOf("url", "room_url", "roomUrl")
            .firstNotNullOfOrNull { data[it]?.trim()?.ifEmpty { null } }
        val pending = goAsync()
        NativeCallRing.postNativeAction("decline", token, roomUrl) { pending.finish() }
    }
}
