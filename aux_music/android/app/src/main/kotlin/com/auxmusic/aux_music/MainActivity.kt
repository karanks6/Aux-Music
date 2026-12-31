package com.auxmusic.aux_music

import android.media.AudioManager
import android.os.Build
import android.content.Context
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel

class MainActivity : AudioServiceActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (!flutterEngine.plugins.has(AudioInterruptionsPlugin::class.java)) {
            flutterEngine.plugins.add(AudioInterruptionsPlugin())
        }
    }
}

// Listen on the audio service's engine, so leaving the activity to answer a
// call doesn't remove the listener. No telephony permissions are needed.
private class AudioInterruptionsPlugin : FlutterPlugin, EventChannel.StreamHandler {
    private lateinit var channel: EventChannel
    private lateinit var bluetooth: BluetoothMediaRoute
    private lateinit var context: Context
    private var removeListener: (() -> Unit)? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        bluetooth = BluetoothMediaRoute(context, binding.binaryMessenger)
        channel = EventChannel(binding.binaryMessenger, "aux_music/call_audio_mode")
        channel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        // Earlier versions use the audio focus callbacks from audio_session.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            events.endOfStream()
            return
        }
        val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
        val callback = AudioManager.OnModeChangedListener { mode ->
            events.success(mode == AudioManager.MODE_RINGTONE ||
                mode == AudioManager.MODE_IN_CALL ||
                mode == AudioManager.MODE_IN_COMMUNICATION ||
                mode == AudioManager.MODE_CALL_SCREENING)
        }
        audio.addOnModeChangedListener(context.mainExecutor, callback)
        removeListener = { audio.removeOnModeChangedListener(callback) }
        callback.onModeChanged(audio.mode)
    }

    override fun onCancel(arguments: Any?) {
        removeListener?.invoke()
        removeListener = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        bluetooth.dispose()
        onCancel(null)
        channel.setStreamHandler(null)
    }
}
