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

                    // ScanResult.informationElements BSS Load IE (ID=11) — API 30+ (Android 11+)
                    // Returns Map<BSSID, utilization%> (0–100). Empty map on Android 10 and below.
                    // BSS Load IE layout: [0–1] station count, [2] channel utilization (0–255), [3–4] admission capacity
                    "getChannelUtilization" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val wifiManager =
                                applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                            val map = HashMap<String, Int>()
                            for (sr in wifiManager.scanResults) {
                                for (ie in sr.informationElements) {
                                    if (ie.id == 11) {
                                        val buf = ie.bytes
                                        buf.rewind()
                                        if (buf.remaining() >= 3) {
                                            buf.position(2)
                                            val raw = buf.get().toInt() and 0xFF
                                            map[sr.BSSID] = raw * 100 / 255
                                        }
                                        break
                                    }
                                }
                            }
                            result.success(map)
                        } else {
                            result.success(HashMap<String, Int>())
                        }
                    }
                    // Native BSSID lookup for connected AP's BSS Load IE — API 30+ (Android 11+)
                    // Reads WifiInfo.getBSSID() then finds the matching ScanResult in the same
                    // WifiManager instance, guaranteeing BSSID format consistency.
                    // Returns utilization% (0–100), or -1 if unavailable / AP omits BSS Load IE.
                    "getConnectedChannelUtilization" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val wifiManager =
                                applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                            val connBssid = wifiManager.connectionInfo?.bssid?.lowercase() ?: ""
                            if (connBssid.isEmpty() || connBssid == "02:00:00:00:00:00") {
                                result.success(-1)
                                return@setMethodCallHandler
                            }
                            var util = -1
                            outer@ for (sr in wifiManager.scanResults) {
                                if (sr.BSSID.lowercase() == connBssid) {
                                    for (ie in sr.informationElements) {
                                        if (ie.id == 11) {
                                            val buf = ie.bytes
                                            buf.rewind()
                                            if (buf.remaining() >= 3) {
                                                buf.position(2)
                                                val raw = buf.get().toInt() and 0xFF
                                                util = raw * 100 / 255
                                            }
                                            break@outer
                                        }
                                    }
                                    break@outer
                                }
                            }
                            result.success(util)
                        } else {
                            result.success(-1)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
