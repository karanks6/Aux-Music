package com.auxmusic.aux_music

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/** Report the Bluetooth media output, not call-only connections or paired devices.
 * Device addresses stay in this engine's memory. Dart receives an opaque number
 * which stays the same when Android assigns a new audio port on reconnection.
 */
internal class BluetoothMediaRoute(context: Context, messenger: BinaryMessenger) :
    AudioDeviceCallback(), EventChannel.StreamHandler {
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val channel = EventChannel(messenger, "aux_music/bluetooth_media_route")
    private val handler = Handler(Looper.getMainLooper())
    private val tokens = mutableMapOf<String, Int>()
    private val media = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
        .build()
    private var sink: EventChannel.EventSink? = null
    private var lastToken = -1

    init {
        channel.setStreamHandler(this)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        audio.registerAudioDeviceCallback(this, handler)
        refresh()
    }

    override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) = refresh()
    override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) = refresh()

    private fun refresh() {
        if (sink == null) return
        handler.removeCallbacksAndMessages(null)
        publish()
        // Audio ports can appear before Android has actually routed media.
        for (delay in listOf(350L, 1000L, 2500L)) {
            handler.postDelayed({ publish() }, delay)
        }
    }

    @Suppress("DEPRECATION")
    private fun publish() {
        val outputs = if (Build.VERSION.SDK_INT >= 33) {
            audio.getAudioDevicesForAttributes(media)
        } else {
            val devices = audio.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList()
            if (devices.any { it.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                    it.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                    it.type == AudioDeviceInfo.TYPE_USB_HEADSET }) emptyList() else devices
        }
        val device = outputs.singleOrNull {
            it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                it.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                it.type == AudioDeviceInfo.TYPE_HEARING_AID
        }
        val token = if (device == null) 0 else {
            val address = if (Build.VERSION.SDK_INT >= 28) device.address else ""
            val id = address.takeUnless { it.isBlank() || it == "02:00:00:00:00:00" }
                ?: device.productName.toString()
            tokens.getOrPut("${device.type}:$id") { tokens.size + 1 }
        }
        if (token != lastToken) {
            lastToken = token
            sink?.success(token)
        }
    }

    override fun onCancel(arguments: Any?) {
        if (sink != null) audio.unregisterAudioDeviceCallback(this)
        handler.removeCallbacksAndMessages(null)
        sink = null
        lastToken = -1
    }

    fun dispose() {
        onCancel(null)
        channel.setStreamHandler(null)
    }
}
