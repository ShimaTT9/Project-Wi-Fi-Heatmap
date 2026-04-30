package com.example.my_first_app

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    private val CHANNEL = "com.example.my_first_app/wifi"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // WifiInfo.getFrequency() — API 21+, works on Android 10
                    // Returns frequency in MHz (e.g. 2437 = CH 6, 5180 = CH 36)
                    "getFrequency" -> {
                        val wifiManager =
                            applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                        result.success(wifiManager.connectionInfo.frequency)
                    }

                    // WifiInfo.getWifiStandard() — API 30+ (Android 11+)
                    // Returns: 4=Wi-Fi 4(n), 5=Wi-Fi 5(ac), 6=Wi-Fi 6(ax), 7=Wi-Fi AD
                    // Returns -1 on Android 10 and below
                    "getWifiStandard" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val wifiManager =
                                applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                            result.success(wifiManager.connectionInfo.wifiStandard)
                        } else {
                            result.success(-1)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
