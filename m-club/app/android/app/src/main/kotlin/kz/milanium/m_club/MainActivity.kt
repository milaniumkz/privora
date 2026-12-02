package kz.milanium.m_club

import android.util.Base64
import com.google.android.play.core.integrity.IntegrityManagerFactory
import com.google.android.play.core.integrity.StandardIntegrityManager.PrepareIntegrityTokenRequest
import com.google.android.play.core.integrity.StandardIntegrityManager.StandardIntegrityTokenRequest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.security.MessageDigest

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kz.privora/reward_device")
            .setMethodCallHandler { call, result ->
                if (call.method != "prove") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val nonce = call.argument<String>("nonce")
                val installation = call.argument<String>("installation")
                val project = call.argument<String>("projectNumber")?.toLongOrNull()
                if (nonce == null || installation == null || project == null) {
                    result.error("DEVICE_UNAVAILABLE", "Play Integrity not configured", null)
                    return@setMethodCallHandler
                }
                val digest = MessageDigest.getInstance("SHA-256")
                    .digest("$nonce:$installation".toByteArray(Charsets.UTF_8))
                val hash = Base64.encodeToString(digest, Base64.NO_WRAP or Base64.NO_PADDING or Base64.URL_SAFE)
                IntegrityManagerFactory.createStandard(applicationContext)
                    .prepareIntegrityToken(PrepareIntegrityTokenRequest.builder().setCloudProjectNumber(project).build())
                    .addOnSuccessListener { provider ->
                        provider.request(StandardIntegrityTokenRequest.builder().setRequestHash(hash).build())
                            .addOnSuccessListener { response -> result.success(mapOf("integrityToken" to response.token())) }
                            .addOnFailureListener { result.error("DEVICE_UNAVAILABLE", "Play Integrity could not verify this installation", null) }
                    }
                    .addOnFailureListener { result.error("DEVICE_UNAVAILABLE", "Play Integrity could not be prepared", null) }
            }
    }
}
