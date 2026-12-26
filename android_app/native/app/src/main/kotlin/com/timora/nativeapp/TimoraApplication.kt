package com.timora.nativeapp

import android.app.Application
import com.timora.nativeapp.data.NetStatus
import com.timora.nativeapp.data.TimoraZone

/** Пояс вуза — до любых дат в процессе: и для экранов, и для виджета и фоновых задач, которые стартуют без них. */
class TimoraApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        NetStatus.init(this)
        TimoraZone.monitorDeviceTimeZone(this)
        TimoraZone.applyStored(this)
    }
}
