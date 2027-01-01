package com.softech.branch_ops

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Geocoder
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.google.mlkit.common.MlKitException
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.devanagari.DevanagariTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import androidx.core.app.NotificationManagerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale
import kotlin.concurrent.thread

private const val NOTIFICATION_REQUEST = 7301

class MainActivity : FlutterActivity() {
    private var pendingNotification: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Android 13+: the on-duty foreground-service notification needs POST_NOTIFICATIONS.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "branch_ops/notifications")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "request" -> requestNotifications(result)
                    // No prompt: true when notifications can show (also false if blocked before Android 13).
                    "enabled" -> result.success(NotificationManagerCompat.from(this).areNotificationsEnabled())
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "branch_ops/text_reader")
            .setMethodCallHandler { call, result ->
                val path = call.argument<String>("path")
                when {
                    call.method != "read" -> result.notImplemented()
                    path == null -> result.error("bad_image", "No photo", null)
                    else -> readText(path, result)
                }
            }
        // Label printing: where a printer is paired, and where a refused permission is allowed again.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "branch_ops/settings")
            .setMethodCallHandler { call, result ->
                val intent = when (call.method) {
                    "bluetooth" -> Intent(Settings.ACTION_BLUETOOTH_SETTINGS)
                    "app" -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
                    else -> null
                }
                if (intent == null) {
                    result.notImplemented()
                } else {
                    startActivity(intent)
                    result.success(null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "branch_ops/address")
            .setMethodCallHandler { call, result ->
                val lat = call.argument<Double>("lat")
                val lng = call.argument<Double>("lng")
                when {
                    call.method != "lookup" -> result.notImplemented()
                    lat == null || lng == null -> result.error("bad_position", "No position", null)
                    else -> lookUpAddress(lat, lng, result)
                }
            }
    }

    /** The phone's own address lookup, for the stamp on a delivery photo. Answers null when it finds nothing. */
    private fun lookUpAddress(lat: Double, lng: Double, result: MethodChannel.Result) {
        if (!Geocoder.isPresent()) {
            result.success(null)
            return
        }
        // The lookup goes over the network and blocks.
        thread {
            val found = try {
                @Suppress("DEPRECATION")
                Geocoder(applicationContext, Locale("en", "IN")).getFromLocation(lat, lng, 1)?.firstOrNull()
            } catch (e: Exception) {
                null
            }
            val place = found?.let {
                mapOf(
                    "city" to (it.locality ?: it.subAdminArea),
                    "state" to it.adminArea,
                    "country" to it.countryName,
                    "countryCode" to it.countryCode,
                    "address" to it.getAddressLine(0),
                )
            }
            runOnUiThread { result.success(place) }
        }
    }

    private fun requestNotifications(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        if (pendingNotification != null) {
            result.error("busy", "A notification request is already open", null)
            return
        }
        pendingNotification = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_REQUEST)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != NOTIFICATION_REQUEST) return
        pendingNotification?.success(grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED)
        pendingNotification = null
    }

    /** Reads a photo on the device: English first, Hindi / Marathi when that script is present. */
    private fun readText(path: String, result: MethodChannel.Result) {
        val image = try {
            InputImage.fromFilePath(this, Uri.fromFile(File(path)))
        } catch (e: Exception) {
            result.error("bad_image", e.message, null)
            return
        }
        val latin = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        val devanagari = TextRecognition.getClient(DevanagariTextRecognizerOptions.Builder().build())
        run(latin, image) { english, error ->
            run(devanagari, image) { hindi, _ ->
                val indic = hindi?.text?.count { it in 'ऀ'..'ॿ' } ?: 0
                val best = if (hindi != null && (english == null || indic >= 10)) hindi else english
                when {
                    best != null -> result.success(lines(best))
                    (error as? MlKitException)?.errorCode == MlKitException.UNAVAILABLE ->
                        result.error("not_ready", error.message, null)
                    else -> result.error("failed", error?.message, null)
                }
            }
        }
    }

    private fun run(client: TextRecognizer, image: InputImage, done: (Text?, Exception?) -> Unit) {
        client.process(image).addOnCompleteListener { task ->
            client.close()
            if (task.isSuccessful) done(task.result, null) else done(null, task.exception)
        }
    }

    private fun lines(text: Text): List<Map<String, Any>> =
        text.textBlocks.flatMap { it.lines }.map { line ->
            val box = line.boundingBox
            mapOf(
                "text" to line.text,
                "left" to (box?.left ?: 0),
                "top" to (box?.top ?: 0),
                "right" to (box?.right ?: 0),
                "bottom" to (box?.bottom ?: 0),
            )
        }
}
