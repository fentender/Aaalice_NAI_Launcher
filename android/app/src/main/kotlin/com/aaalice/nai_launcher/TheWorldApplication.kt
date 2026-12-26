package com.aaalice.nai_launcher

import android.app.Application
import com.cloudwebrtc.webrtc.audio.AudioSwitchManager

class TheWorldApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        // 生图只使用数据通道，WebRTC 无需接管 Android 的通话音频会话。
        AudioSwitchManager.setAudioSessionManagementEnabled(false)
    }
}
