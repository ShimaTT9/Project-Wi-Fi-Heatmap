package com.example.my_first_app

import android.annotation.TargetApi
import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

class MainActivity : FlutterActivity() {

    private val CHANNEL = "com.example.my_first_app/wifi"
    private val FILES_CHANNEL = "com.example.my_first_app/files"

    // Channel width of the connected AP for getLinkInfo, read from the scan
    // results Android already holds (no new scan). Looked up again on a roam,
    // or after 10 s while the AP is missing from them.
    private var widthBssid: String? = null
    private var widthCode = -1
    private var widthAt = 0L

    private fun connectedWidth(wifiManager: WifiManager, bssid: String?): Int {
        if (bssid == null || bssid == "02:00:00:00:00:00") return -1
        val now = System.currentTimeMillis()
        if (bssid != widthBssid || (widthCode < 0 && now - widthAt > 10_000)) {
            widthBssid = bssid
            widthAt = now
            widthCode = try {
                wifiManager.scanResults.firstOrNull { it.BSSID?.lowercase() == bssid }
                    ?.channelWidth ?: -1
            } catch (e: SecurityException) {
                -1
            }
        }
        return widthCode
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Exported reports. Both calls run off the main thread.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILES_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // JPEG of a PNG image; Bitmap.compress is far faster than encoding in Dart
                    "pngToJpeg" -> {
                        val png = call.argument<ByteArray>("png")!!
                        val quality = call.argument<Int>("quality") ?: 92
                        inBackground(result) {
                            val bitmap = BitmapFactory.decodeByteArray(png, 0, png.size)
                                ?: throw IllegalArgumentException("Not an image")
                            val out = ByteArrayOutputStream()
                            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
                            bitmap.recycle()
                            out.toByteArray()
                        }
                    }

                    // Writes a file to Download/SignalScout; returns where it went
                    "saveToDownloads" -> {
                        val name = call.argument<String>("name")!!
                        val mime = call.argument<String>("mime")!!
                        val bytes = call.argument<ByteArray>("bytes")!!
                        inBackground(result) {
                            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                                throw UnsupportedOperationException(
                                    "Saving to Downloads needs Android 10 or later; use Share instead"
                                )
                            }
                            saveToDownloads(name, mime, bytes)
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                val wifiManager =
                    applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                when (call.method) {
                    // One snapshot of the connected link from WifiInfo, so RSSI, link speed,
                    // frequency and BSSID all describe the same moment. Null when not connected.
                    // SSID/BSSID need the location permission; without it Android hides them.
                    "getLinkInfo" -> {
                        @Suppress("DEPRECATION")
                        val info = wifiManager.connectionInfo
                        if (info == null || info.frequency <= 0 || info.rssi <= -127) {
                            result.success(null)
                        } else {
                            result.success(
                                hashMapOf<String, Any?>(
                                    "rssi" to info.rssi,
                                    "linkSpeed" to info.linkSpeed,
                                    "frequency" to info.frequency,
                                    "ssid" to info.ssid,
                                    "bssid" to info.bssid,
                                    // WifiInfo.getWifiStandard() — API 30+ (Android 11+), -1 before
                                    "standard" to
                                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) info.wifiStandard
                                        else -1,
                                    // ScanResult channel width code (0 = 20 MHz … 5 = 320 MHz), -1 if unknown
                                    "width" to connectedWidth(wifiManager, info.bssid?.lowercase()),
                                )
                            )
                        }
                    }

                    // Android API level, e.g. 29 = Android 10
                    "getSdkInt" -> result.success(Build.VERSION.SDK_INT)

                    // Per-AP details from ScanResult that wifi_scan does not expose — API 30+
                    // (Android 11+); empty map before. Keyed by lower-case BSSID:
                    //   util      BSS Load IE (ID 11) channel utilization %, -1 if the AP omits it.
                    //             IE layout: [0–1] station count, [2] utilization (0–255), [3–4] capacity
                    //   standard  raw Wi-Fi standard code (8 = Wi-Fi 7, which wifi_scan reports as unknown)
                    //   width     raw channel width code (5 = 320 MHz, also unknown to wifi_scan)
                    "getScanDetails" -> {
                        val map = HashMap<String, HashMap<String, Int>>()
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            for (sr in wifiManager.scanResults) {
                                val bssid = sr.BSSID?.lowercase() ?: continue
                                var util = -1
                                for (ie in sr.informationElements) {
                                    if (ie.id == 11) {
                                        val buf = ie.bytes
                                        buf.rewind()
                                        if (buf.remaining() >= 3) {
                                            buf.position(2)
                                            util = (buf.get().toInt() and 0xFF) * 100 / 255
                                        }
                                        break
                                    }
                                }
                                map[bssid] = hashMapOf(
                                    "util" to util,
                                    "standard" to sr.wifiStandard,
                                    "width" to sr.channelWidth,
                                )
                            }
                        }
                        result.success(map)
                    }

                    // Native BSSID lookup for connected AP's BSS Load IE — API 30+ (Android 11+)
                    // Reads WifiInfo.getBSSID() then finds the matching ScanResult in the same
                    // WifiManager instance, guaranteeing BSSID format consistency.
                    // Returns utilization% (0–100), or -1 if unavailable / AP omits BSS Load IE.
                    "getConnectedChannelUtilization" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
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

    // Runs `work` on its own thread and reports back on the main thread, where
    // Flutter expects the result
    private fun inBackground(result: MethodChannel.Result, work: () -> Any?) {
        val main = Handler(Looper.getMainLooper())
        Thread {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("FAILED", e.message ?: e.toString(), null) }
            }
        }.start()
    }

    // MediaStore lets an app add files to Downloads without any storage
    // permission (Android 10+). The file stays hidden until it is complete.
    @TargetApi(Build.VERSION_CODES.Q)
    private fun saveToDownloads(name: String, mime: String, bytes: ByteArray): String {
        val folder = Environment.DIRECTORY_DOWNLOADS + "/SignalScout"
        val resolver = applicationContext.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, folder)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IllegalStateException("Could not create $name in Downloads")
        try {
            val stream = resolver.openOutputStream(uri)
                ?: throw IllegalStateException("Could not write $name")
            stream.use { it.write(bytes) }
            resolver.update(
                uri,
                ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) },
                null,
                null,
            )
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
        // Android adds " (1)" and so on when the name is taken
        val saved = resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
            ?: name
        return "$folder/$saved"
    }
}
